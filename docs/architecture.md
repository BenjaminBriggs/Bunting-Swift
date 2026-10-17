# Bunting Swift SDK — Architecture

## Overview

The SDK is a locally-evaluating feature flag client for Apple platforms. It fetches a
signed JSON config artifact from a CDN, verifies the signature, caches the artifact
on disk, and evaluates all flags in-process with no server round-trips at read time.

```
App binary
  └── Bunting (@MainActor @Observable class)
        ├── ConfigStore (actor)   — fetch, verify, cache
        ├── OverridesStore (actor) — developer overrides via UserDefaults
        ├── BuntingIdentity (actor) — keychain-backed device UUID
        ├── MemoizationCache      — sub-µs repeated reads
        └── FlagEvaluator         — stateless, created per evaluation
```

## Concurrency Model

`Bunting` is a `@MainActor`-isolated `@Observable` class. All public flag-access
methods are synchronous and safe to call from SwiftUI body or any `@MainActor` context.

Internal components (`ConfigStore`, `OverridesStore`, `BuntingIdentity`) are Swift
actors. They manage their own isolated state and expose async interfaces. `Bunting`
talks to them asynchronously but exposes synchronous read paths by working from
in-memory snapshots:

- On startup a `Task` primes the snapshots (loads cached config, overrides, local ID).
- `configuration`, `overridesSnapshot`, and `cachedLocalID` are `@MainActor` properties
  updated whenever the underlying actors report a change.
- Flag reads consult only these snapshots — no `await` at read time.

### Instance Modes

The backing components are optional, giving three modes:

1. **Configured** (via `configure(...)`, or `shared` when the plist loads): all
   three actors present; fetch, cache, Keychain identity, and persisted overrides
   all active.
2. **Unconfigured fallback**: `Bunting.shared` never traps. If `BuntingConfig.plist`
   can't be loaded (missing target membership, or a host process like Xcode
   Previews whose `Bundle.main` isn't the app), `shared` logs an error and returns
   an instance with no `ConfigStore` — flag reads return call-site defaults,
   overrides and identity remain live, `refresh()` is a no-op, and status
   properties stay `nil`. `configure(...)` still throws, preserving a loud
   failure path for real misconfiguration.
3. **Preview** (`Bunting.preview(...)`): no actors at all — configuration,
   overrides, and identity are injected synchronously at init, so the first
   SwiftUI preview frame is already populated. No network, Keychain,
   UserDefaults, or disk I/O; bucketing is deterministic via a fixed default
   `localID`.

## Flag Evaluation Engine

`FlagEvaluator` is a stateless struct created per evaluation request. The algorithm:

1. **Override check**: if `overridesSnapshot[key]` is set, return it immediately.
2. **Memoization**: compute a `CacheKey` from `(flagKey, environment, contextHash,
   overridesVersion, configVersion)`. Return the cached result if present.
3. **Variant loop**: retrieve the flag's `EnvironmentConfig` for the active environment,
   sort variants by ascending `order`, and evaluate each:
   - **Conditional**: all `conditions` must pass → return `value`.
   - **Test**: the test's `conditions` must pass → bucket user → return the assigned
     group's entry in `values`. The variant matches only when the user lands in a group
     **and** that group has a value; a remainder bucket (groups summing to under 100),
     a valueless group, or a groupless test skips the variant and evaluation continues.
   - **Rollout**: all `conditions` must pass → bucket user → return `value` if bucket ≤ percentage.
   - **Unrecognized**: a placeholder the decoder kept for a variant it couldn't
     understand; it never matches.
4. **Fallback**: return `EnvironmentConfig.default`.

First match wins. No variant is reconsidered after a match.

The config fingerprint's path functions (`pathCount`, `resolvePathIndex`) mirror this loop
exactly: an unrecognized placeholder occupies one path that is never selected, a test
contributes one path per group of the referenced test (none if the test is missing or
groupless), and a group's path is selected only when that group has a value.

### Config Decoding

`BuntingConfiguration` decodes `config.json` by the v1 wire contract, mirroring the
admin's reference decoder (`bunting-admin/src/lib/artifact-decoder.ts`; the conformance
bundle's `decoding` set pins it). The artifact is first read into a raw JSON tree
(`WireValue`), then `ArtifactDecoder` applies the rules entry by entry, so one bad entry
never fails the container around it:

- **Header (strict)**: invalid JSON, `schema_version` other than `1`, a missing
  `config_version` or `app_identifier`, a `published_at` that isn't an ISO 8601 UTC
  instant, or a `flags`/`tests`/`rollouts` container that isn't an object throws
  `ConfigArtifactRejection`. `tests` and `rollouts` may be absent.
- **Flags**: an unknown `type`, a missing environment, a `default` that doesn't match the
  type, or `variants` that isn't an array skips the flag (it is left out of the
  configuration, so accessors return the call-site default and the fingerprint omits it).
- **Variants**: an unknown `type`, a missing or mistyped value, or a missing test/rollout
  reference becomes a `VariantType.unrecognized` placeholder at the same `order`. A
  variant without an integer `order` is dropped.
- **Conditions**: an unknown `type` or `operator`, or `values` that aren't all strings,
  becomes `Condition.unrecognized` (type and operator `.unrecognized`), which never
  matches, including inside test and rollout preconditions.
- **Tests and rollouts**: a missing salt, groups that aren't uniquely named integer
  percentages summing to at most 100, or a rollout percentage that isn't an integer from
  0 to 100 drops the entry; variants referencing it never match.
- **Values (C2)**: decoded by the flag's declared type, never by JSON shape. `int`
  accepts a whole number (`2.0` is `2`) within JavaScript's safe-integer range; `double`
  accepts any finite number; `string` and `json` are strings taken verbatim; `date` is
  `YYYY-MM-DDTHH:MM:SS[.fff]Z` on a real calendar date (fields checked one by one,
  year 0001 or later, no `24:00`, no leap seconds, at most 3 fraction digits).
- Unknown keys are ignored everywhere.

Every skipped, dropped or unrecognized entry is reported as a `ConfigDecodingIssue`
from `BuntingConfiguration.decode(artifact:)` and logged once per decode.

### Condition Evaluation

`ConditionEvaluator` handles each `ConditionType`:

| Type | Operators |
|---|---|
| `os_version`, `app_version`, `build_number` | `equals`, `does_not_equals`, `between`, `greater_than`, `greater_than_or_equal`, `less_than`, `less_than_or_equal` |
| `platform`, `device_model`, `region`, `language` | `in`, `not_in` (exact match) |
| `device_class` | `in`, `not_in` (exact match); a condition against an absent context value never matches |
| `custom_attribute` | `custom` — delegates to the app-supplied resolver closure |

`platform` and `device_class` are orthogonal axes, not a hierarchy: an iPad reports
`platform: "ios"` and `device_class: "tablet"`, not a separate `"ipados"` platform value.
`platform` values are lowercase wire strings (`ios`, `android`, `macos`, `watchos`, `tvos`,
`visionos`, `web`; `unknown` if undetected). `device_class` values are `phone`, `tablet`,
`desktop`, `tv`, `watch`, `headset`.

`custom_attribute` conditions first check `EvaluationContext.reservedAttributes` — a
small set of SDK-populated attributes (currently just `manufacturer`, always `"apple"`
on Apple platforms) — before falling through to the app-supplied resolver closure. This
lets the admin target `custom_attribute` rules against `manufacturer` without any app code.

Conditions within a list are ANDed. There is no built-in OR; use separate variants with
lower `order` values to express OR logic.

### Bucketing Algorithm

Used by both `Test` and `Rollout` variants to assign users deterministically:

```
input  = UTF-8 bytes of "\(salt):\(localID)"
hash   = SHA-256(input)
value  = first 8 bytes interpreted as big-endian UInt64
bucket = (value % 100) + 1          // result: 1–100
```

The same `(salt, localID)` pair always produces the same bucket. Changing the salt
re-randomises enrollment. The local ID is the device's keychain-backed UUID, so it
persists across reinstalls and is shared across the developer's apps when a
`keychainAccessGroup` is configured.

## Configuration Storage and Caching

`ConfigStore` manages the full lifecycle of the config artifact:

1. **Bootstrap**: reads `BuntingConfig.plist` from the app bundle to get the CDN
   endpoint URL, public keys, and fetch policy.
2. **ETag caching**: issues conditional `GET` requests with `If-None-Match`. A
   `304 Not Modified` response skips parsing and signature verification entirely.
3. **Hard TTL**: forces a refresh after `hard_ttl_days` days regardless of ETags,
   defending against a CDN serving a stale response indefinitely.
4. **Rate limiting**: respects `min_interval_seconds` between fetches to prevent
   hammering the CDN on every foreground resume.
5. **Atomic writes**: the verified config bytes and their detached JWS are written to
   `Application Support` atomically. The signature (`config_v1.json.sig`) is written first
   so that a crash between the two writes leaves an unverifiable pair rather than a
   silently unverified config.
6. **Metadata persistence**: ETag, last-fetch timestamp, and TTL are persisted alongside
   the config so rate limiting and TTL survive process restarts.

On fetch failure or signature verification failure, `ConfigStore` falls back to the
last cached config. The persisted JWS (`config_v1.json.sig`) is re-verified over the
exact cached bytes on every load; a missing or invalid signature, or a cache the decoder
rejects, deletes both cache files and falls through to the bundled seed.

A fetched artifact that verifies but is rejected by the decoder (for example a newer
`schema_version`) never replaces the active config or the cache. `ConfigStore` reports
`didCompleteFetch(success: false, error:)` with the `ConfigArtifactRejection` and persists
the attempt's time, so the `min_interval_seconds` rate limit holds across relaunches
instead of re-downloading the same artifact on every launch. If no cache exists, the bundled seed config (if
present) is used. Flags return their code-provided default values if no config is
available at all.

**Migration note**: installs upgrading from a version without signature persistence have no
`config_v1.json.sig` alongside the cache. The first launch discards the existing cache and
falls back to the seed until the startup refresh restores a verified cache.

## JWS Signature Verification

The publisher writes two artifacts: `<app>/config.json` and `<app>/config.json.sig` (a
detached JWS, RFC 7797 `b64:false`, over the exact bytes of `config.json`). Clients check
for the compact JWS in the `x-bunting-signature` response header on the `config.json`
response first; if absent, they fetch `config.json.sig` from the same path. Raw S3/MinIO
serving with the `.sig` file is fully supported; CDN header injection is an optimization
that saves one request.

The SDK verifies the signature on every successful fetch:

1. Read the compact JWS from the `x-bunting-signature` response header; if absent, issue
   a GET to `<endpoint>.sig`.
2. Validate the protected header strictly — `alg` must be `RS256`, `b64` must be `false`,
   and `crit` must be exactly `["b64"]` — before the `kid` is trusted for key lookup.
3. Locate the matching public key by `kid` from the `public_keys` array in
   `BuntingConfig.plist`.
4. Verify the RS256 signature over the raw response bytes using `SecKeyVerifySignature`.
5. On success, persist the config bytes and JWS atomically. On failure, discard the
   response and retain the cache.

`ConfigSource` records where the active configuration came from: `.fetched` (fresh, verified
in this process), `.cache` (disk cache, re-verified on load), or `.seed` (bundled seed,
unverified at runtime). `signatureVerified` is `true` only for `.fetched` and `.cache`; the
seed's integrity story is verification at fetch time by `bunting-cli` plus the app bundle's
code signature.

Multiple public keys are supported to allow zero-downtime key rotation: publish with
both the old and new keys in the plist, rotate the signing key in the admin backend,
then remove the old key in a subsequent app release.

**Replay is not detected.** Signatures carry no expiry, and `config_version` is not
checked for monotonicity. An attacker who controls the CDN or object storage layer
can serve any previously-signed artifact indefinitely; the SDK verifies it successfully
and accepts it as valid, even if a newer config has since been published. This is a
standard limitation of offline signature verification — there is no online authority
to ask "is this still current?" Short cache TTLs and key rotation bound the exposure
window but do not eliminate it.

## Memoization

`MemoizationCache` is a thread-safe in-memory cache keyed by:

```
(flagKey, environment, contextHash, overridesVersion, configVersion)
```

`contextHash` is a stable hash of the `EvaluationContext` fields that affect condition
evaluation (platform, device class, OS version, app version, build number, device model,
region, language, and reserved attributes such as `manufacturer`).
The cache is invalidated:

- Entirely: on config refresh, environment switch, or `clearAllOverrides()`
- Per-flag: on `setOverride(_:value:)` or `clearOverride(_:)`

Hot-path performance is <2µs for a cache hit; cold-path (miss + full evaluation) is
<100µs for typical flag configurations.

## Auto-Refresh

`Bunting` registers for foreground notifications:

- **iOS / tvOS / visionOS**: `UIApplication.willEnterForegroundNotification`
- **macOS**: `NSApplication.willBecomeActiveNotification`

On each notification, `refresh()` is called. `ConfigStore` applies rate limiting, so
the CDN is not contacted more frequently than `min_interval_seconds`. This value is
required in `BuntingConfig.plist` (the SDK has no built-in fallback); the admin generates
the plist with a default of 21600 seconds (6 hours).
watchOS does not register a foreground observer; call `refresh()` manually if needed.

## Identity Management

`BuntingIdentity` stores a `UUID` in the device's iCloud Keychain:

- Scoped to the team ID by default; pass a `keychainAccessGroup` to share across apps.
- Survives app uninstall and reinstall (iCloud Keychain sync).
- Never transmitted to any server — used only for local bucketing.
- Can be reset via `resetIdentity()`, which generates a new UUID and invalidates the
  memoization cache (new identity may produce different bucket assignments).

## Override System

`OverridesStore` persists developer overrides to `UserDefaults`. Overrides take
priority over all evaluated variants and are intended for development and QA only.
They are surfaced in `BuntingDebugView`.

Override precedence: local override → evaluated variant → environment default.

## SwiftUI Integration

`Bunting` is `@Observable`, so SwiftUI views reading `Bunting.shared` properties
(e.g., `configuration`, `environment`) automatically re-render when they change.

Two built-in views are provided:

- `BuntingInfoView` — read-only: environment, config version, signature status, config source, device ID.
- `BuntingDebugView` — interactive: all of the above plus per-flag override controls.

The `@Environment(\.bunting)` key provides access to `Bunting.shared` through the
SwiftUI environment, avoiding prop drilling in large view hierarchies.
