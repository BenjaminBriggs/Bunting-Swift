# Bunting Swift SDK — AI Assistant Guide

Bunting is a self-hosted feature flag system for Apple platforms. This SDK fetches a
signed JSON config artifact from a CDN, verifies it offline using RS256, caches it on
disk, and evaluates all flags locally with no server round-trips at read time.

**See [README.md](README.md) for full usage, API reference, and integration guide.**

## Source tree

```
Sources/
  Bunting/              # Core SDK library
    Models/             # Config, Flag, Variant, Condition data types
    Evaluation/         # FlagEvaluator (stateless), ConditionEvaluator, MemoizationCache
    Storage/            # ConfigStore (actor), OverridesStore (actor)
    Identity/           # BuntingIdentity (actor) — iCloud Keychain-backed UUID
    SwiftUI/            # BuntingInfoView, BuntingDebugView, EnvironmentValues
    Generated/          # Base types (BuntingPaths, FlagDescriptor) the codegen plugin extends
    Support/            # Logging
  BuntingVerify/        # JWS/RS256 signature verification — shared by Bunting and bunting-cli
  bunting-cli/          # Executable: fetches config.json from backend (used by FetchConfigPlugin)
  bunting-codegen/      # Executable: generates typed Swift accessors from config JSON

Plugins/
  FetchConfigPlugin/    # Command plugin — wraps bunting-cli; run via `swift package plugin fetch-config`
  BuntingCodegenPlugin/ # Build tool plugin — wraps bunting-codegen; runs automatically at build time

Tests/
  BuntingTests/         # Unit tests: bucketing, condition evaluation, config store
                        # transport/caching/fallback, JWS signature verification, config
                        # fingerprint, test/rollout evaluation, decoding alignment, core
                        # evaluator/memoization/overrides/facade, codegen, CLI
                        # Conformance/ — vendored cross-language test vectors (bucketing,
                        # evaluation, fingerprint, signature, bootstrap, decoding) generated
                        # by the admin; ConformanceRunnerTests.swift is the v1 wire contract
                        # completion gate and pins the bundle version. Sync via `rm -rf
                        # Tests/BuntingTests/Conformance && cp -R ../bunting-admin/conformance
                        # Tests/BuntingTests/Conformance`, then bump `bundleVersion`.
                        # CLITests.swift exercises the built `bunting-cli` binary against a
                        # BSD-socket LocalFixtureServer on 127.0.0.1 (CI-safe on GitHub
                        # Actions runners; see .github/workflows/swift.yml).

Example/
  BuntingExample.xcodeproj
  BuntingExample/       # iOS demo app
  README.md             # Example app walkthrough

docs/
  architecture.md       # Concurrency model, evaluation engine, caching, memoization
  plugins.md            # FetchConfigPlugin + BuntingCodegenPlugin reference
  quick-reference.md    # Cheat sheet of common SDK operations
```

## Dev commands

```bash
swift build                                   # Build all targets
swift test                                    # Run unit tests
swift package plugin fetch-config            # Download config.json from BuntingConfig.plist endpoint
swift package generate-documentation --target Bunting  # Build DocC
```

## Canonical facts

The single source of truth for platforms, environments, flag types, signing, the bootstrap plist, and the fallback chain is the human documentation — do not restate or duplicate it here (that is how docs drift):

- `README.md` — full usage and API reference
- `docs/` (this repo) — `architecture.md`, `plugins.md`, `quick-reference.md`
- `../docs/` (Bunting root) — cross-cutting system docs (see `../docs/README.md`)

## Key conventions

**Synchronous flag accessors** — `bool/string/int/double/date/jsonData(key:default:)` are
`@MainActor` synchronous. Never add `await` to a flag read. Only `refresh()` and
`resetIdentity()` are `async`. Override methods (`setOverride`, `clearOverride`,
`clearAllOverrides`) and status properties (`configVersion`, `publishedAt`,
`signatureVerified`, `configSource`, `localID`) are also synchronous.

**Concurrency model** — `Bunting` is a `@MainActor @Observable` class. Internal components
(`ConfigStore`, `OverridesStore`, `BuntingIdentity`) are Swift actors. Flag reads operate
from `@MainActor` in-memory snapshots primed at startup — there is no actor hop at read time.

**Codegen fails the build only on name collisions**: if `BuntingConfig.json` is missing or
invalid, `BuntingCodegenPlugin` emits a fallback file that extends the library's `BuntingPaths`
(it never redeclares library types). Flags with an unknown `type` or a development `default`
that doesn't match the declared type are skipped with a warning. Two flags (or a flag and a
public `Bunting` property) mapping to the same Swift identifier is a hard error naming both
keys. String-based access always works; typed accessor paths (e.g., `\.store.myFlag`) compile
only once the seed JSON is present. Generated namespace structs are `@MainActor`, and
`CodegenCompileTests` compiles the output with and without MainActor default isolation.

**No force-unwraps in production paths** — use guarded unwraps or provide defaults.

**Evaluation order**: override → first matching variant (ascending `order`) → environment default.
Conditions within a variant are ANDed; use separate variants with lower `order` to express OR.

**Bucketing**: `SHA-256("\(salt):\(localID)")` → first 8 bytes big-endian UInt64 → `(value % 100) + 1` → bucket 1–100.

**watchOS**: no foreground notification observer — call `refresh()` manually if needed.
