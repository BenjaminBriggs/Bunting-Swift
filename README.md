<div align="center">
  <img src="docs/assets/logotype-swift.png" alt="Bunting Swift SDK" width="400" />
</div>

# Bunting Swift SDK

A self-hosted, open-source feature flag and rollout system for Apple platforms.

> [!TIP]
> Full documentation for the dashboard, SDK integration, and self-hosting lives at **[benjaminbriggs.github.io/Bunting-Documentation](https://benjaminbriggs.github.io/Bunting-Documentation/)**.

## Features

- **Offline-First**: Local evaluation with signed artifact verification
- **Strongly-Typed**: Generated accessors for type-safe flag access (with resilient fallback)
- **Secure**: JWS signature verification with RS256
- **Privacy-Preserving**: Deterministic bucketing with device-local UUID
- **Multi-Environment**: Support for development, beta, and production
- **Config Fingerprint**: Compact code capturing exactly which value every flag resolved to on a device; paste it into the admin to decode a user's flag state for support and bug reports
- **Debug UI**: Built-in override and inspection tools
- **Build Resilient**: Codegen falls back when the seed config is missing or invalid and skips flags it can't type, failing the build only when two flags map to the same Swift name

## Requirements

- iOS 18.0+
- macOS 15.0+
- watchOS 11.0+
- tvOS 18.0+
- visionOS 2.0+
- Swift 6.0+
- Xcode 16+

## Installation

### Swift Package Manager

Add Bunting to your `Package.swift`:

```swift
dependencies: [
    // Replace with the actual URL once the repo is published
    .package(url: "https://github.com/<your-org>/bunting-sdk-swift.git", from: "1.0.0")
]
```

Or add it via Xcode:
1. File > Add Package Dependencies
2. Enter the repository URL
3. Select your target and add the package

## Example App

A complete iOS example application is available in the `Example/` directory demonstrating:

- Basic integration and configuration
- Reading all flag types
- Debug panel with overrides
- Configuration inspection
- Identity management

**Quick start**: See [docs/quick-reference.md](docs/quick-reference.md) for a cheat sheet of common operations.

## Quick Start

### 1. Add Bootstrap Configuration

Create `BuntingConfig.plist` in your app bundle (ensure **Target Membership** is checked). The admin can generate this file for you at `GET /api/bootstrap/plist?appIdentifier=<your-app>`; a platform-neutral JSON equivalent of the same bootstrap document is also available at `/api/bootstrap/json` for non-Apple consumers — Apple apps should keep using the plist:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>endpoint_url</key>
    <string>https://cdn.example.com/flags/my-app/config.json</string>
    <key>public_keys</key>
    <array>
        <dict>
            <key>kid</key>
            <string>key-2025-01</string>
            <key>pem</key>
            <string>-----BEGIN PUBLIC KEY-----
... your public key ...
-----END PUBLIC KEY-----</string>
        </dict>
    </array>
    <key>fetch_policy</key>
    <dict>
        <key>min_interval_seconds</key>
        <integer>300</integer>
        <key>hard_ttl_days</key>
        <integer>7</integer>
    </dict>
</dict>
</plist>
```

`fetch_policy` is required — the SDK has no built-in fallback for these values.

### 2. Configure Bunting

In your app's entry point:

```swift
import Bunting

@main
struct MyApp: App {
    init() {
        try? Bunting.configure(
            environment: .production
        )
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
```

`configure` throws if `BuntingConfig.plist` is missing or invalid, so a broken
bundle fails loudly. If you skip `configure` entirely, the first access to
`Bunting.shared` auto-creates a production instance — and if the plist can't be
loaded there (missing target membership, or a host like Xcode Previews), it
logs an error and serves call-site defaults with no fetching rather than
crashing. Configure before the first `shared` access; anything that latched the
earlier instance (such as the `\.bunting` environment default) won't see the
new one.

### 3. Use Flags

Flag accessors are synchronous — no `await` needed:

```swift
import Bunting

struct ContentView: View {
    var body: some View {
        VStack {
            if Bunting.shared.bool("store/use_new_paywall_design", default: false) {
                NewPaywallView()
            } else {
                OldPaywallView()
            }
        }
    }
}
```

## Flag Types

Bunting supports six flag types. All accessors are synchronous (`@MainActor`):

```swift
// Boolean
let enabled = Bunting.shared.bool("feature/enabled", default: false)

// String
let message = Bunting.shared.string("ui/welcome_message", default: "Hello")

// Integer
let maxSize = Bunting.shared.int("features/max_upload_size", default: 25)

// Double
let discount = Bunting.shared.double("features/discount", default: 0.10)

// Date (an ISO 8601 UTC instant on the wire)
let deadline = Bunting.shared.date("features/deadline", default: Date())

// JSON (UTF-8 encoded; returned as Data)
if let data = Bunting.shared.jsonData("layout/home_sections") {
    let sections = try? JSONDecoder().decode(HomeSections.self, from: data)
}
```

Each accessor returns the flag's value only when the flag has that type; reading a flag through the wrong accessor (for example an `int` flag via `double`) returns the call-site default.

Only `refresh()` and `resetIdentity()` are `async`.

## Configuration

### Environment Selection

Three environments are available:

```swift
#if DEBUG
try? Bunting.configure(environment: .development)
#elseif BETA
try? Bunting.configure(environment: .beta)
#else
try? Bunting.configure(environment: .production)
#endif
```

### Custom Attributes

Provide custom attribute resolvers for advanced targeting:

```swift
try? Bunting.configure(
    environment: .production,
    customAttributes: { attribute in
        switch attribute {
        case "is_premium":
            return UserDefaults.standard.bool(forKey: "isPremium")
        case "has_active_subscription":
            return SubscriptionManager.shared.isActive
        default:
            return false
        }
    }
)
```

### Keychain Access Group

For sharing identity across apps in the same team:

```swift
try? Bunting.configure(
    environment: .production,
    keychainAccessGroup: "group.com.example.shared"
)
```

## Manual Refresh

Trigger a config refresh manually (async):

```swift
await Bunting.shared.refresh()
```

## Debug Overrides

Set local overrides for testing (synchronous):

```swift
// Set override
Bunting.shared.setOverride("store/use_new_paywall_design", value: true)

// Clear specific override
Bunting.shared.clearOverride("store/use_new_paywall_design")

// Clear all overrides
Bunting.shared.clearAllOverrides()
```

## SwiftUI Debug Views

Bunting includes built-in SwiftUI views for debugging and development:

### BuntingInfoView (Read-Only)

Display configuration status and metadata:

```swift
import SwiftUI
import Bunting

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            BuntingInfoView()
        }
    }
}
```

Shows:
- Current environment
- Config version and publication date
- Signature verification status and config source (fetched/cache/seed)
- Device identity (local ID)
- Config fingerprint, with a copy button for pasting into the admin or a support ticket
- Pull-to-refresh support

### BuntingDebugView (Interactive)

Full debug panel with override controls:

```swift
import SwiftUI
import Bunting

struct DebugMenuView: View {
    var body: some View {
        NavigationStack {
            BuntingDebugView()
        }
    }
}
```

Features:
- All information from `BuntingInfoView`
- Per-flag display grouped by namespace
- Set/clear flag overrides
- Manual refresh trigger
- Reset identity with confirmation
- Clear all overrides with confirmation

### SwiftUI Environment Access

Access Bunting via SwiftUI environment:

```swift
struct MyView: View {
    @Environment(\.bunting) var bunting

    var body: some View {
        Text("Config version: \(bunting.configVersion ?? "unknown")")
    }
}
```

## SwiftUI Previews & Testing

`Bunting.preview(...)` creates a self-contained instance that never touches the
network, Keychain, UserDefaults, or disk — build a configuration in memory and
inject it into the environment:

```swift
#Preview {
    MyFeatureView()
        .environment(\.bunting, .preview(
            configuration: BuntingConfiguration(
                configVersion: "2026-01-01.1",
                flags: [
                    "feature/new_design": Flag(
                        type: .boolean,
                        description: nil,
                        development: EnvironmentConfig(default: .boolean(true), variants: []),
                        beta: EnvironmentConfig(default: .boolean(true), variants: []),
                        production: EnvironmentConfig(default: .boolean(false), variants: [])
                    )
                ]
            ),
            overrides: ["feature/other": .bool(true)]
        ))
}
```

`BuntingInfoView` and `BuntingDebugView` read `\.bunting` from the environment,
so the same injection previews them with realistic data. On a preview instance,
`refresh()` is a no-op, overrides live in memory only, and test/rollout
bucketing is deterministic (a fixed default `localID`). The same factory works
in unit tests to exercise code that takes a `Bunting` instance.

Without a plist, `Bunting.shared` no longer crashes: it logs an error and
serves call-site defaults (see [Configure Bunting](#2-configure-bunting)), so
previews that reach `Bunting.shared` render the unconfigured state instead of
crashing the preview agent.

## Event Observability

Implement `BuntingEventsDelegate` to observe lifecycle events:

```swift
import Bunting
import OSLog

class BuntingObserver: BuntingEventsDelegate {
    private let logger = Logger(subsystem: "com.example.app", category: "bunting")

    func didStartFetch(url: URL) {
        logger.info("Fetching config from \(url)")
    }

    func didCompleteFetch(success: Bool, error: Error?) {
        if success {
            logger.info("Config fetch succeeded")
        } else {
            logger.error("Config fetch failed: \(error?.localizedDescription ?? "unknown")")
        }
    }

    func didVerifySignature(success: Bool) {
        logger.info("Signature verification: \(success ? "passed" : "failed")")
    }

    func didLoadCachedConfig(version: String) {
        logger.info("Loaded cached config version \(version)")
    }

    func didChangeOverride(flagKey: String, value: Any?) {
        if let value {
            logger.debug("Override set: \(flagKey) = \(value)")
        } else {
            logger.debug("Override cleared: \(flagKey)")
        }
    }
}

// Set the delegate
let observer = BuntingObserver()
Bunting.shared.eventsDelegate = observer
```

Available delegate methods (all optional):
- `didStartFetch(url:)` — Config fetch initiated
- `didCompleteFetch(success:error:)` — Config fetch completed
- `didVerifySignature(success:)` — Signature verification result
- `didLoadCachedConfig(version:)` — Cached config loaded
- `didChangeOverride(flagKey:value:)` — Override changed

## Identity Management

Reset the local identity (generates a new UUID, invalidates the memoization cache):

```swift
try await Bunting.shared.resetIdentity()
```

The device identity is stored in iCloud Keychain and survives app reinstalls. It is never transmitted — used only for local bucketing.

## Config Fingerprint

`userFingerprint` returns a compact `<config_version>.<HEX>` string that captures exactly which resolution path every flag took for the active environment and this device — useful to attach to support tickets, logs, or analytics. It is synchronous and returns `nil` until a configuration and the device identity have loaded.

```swift
if let fingerprint = Bunting.shared.userFingerprint {
    logger.info("config fingerprint: \(fingerprint)")
}
```

Paste the string into the Bunting admin to decode it back to each flag's resolved value and the reason it resolved that way, without re-running evaluation. The fingerprint reflects the published artifact's resolution for this client; local overrides are not included.

## Architecture

### Components

- **ConfigStore**: Manages fetching, signature verification, and caching of configuration (Swift actor)
- **BuntingIdentity**: Keychain-backed persistent UUID for deterministic bucketing (Swift actor)
- **FlagEvaluator**: Stateless condition and flag evaluation engine
- **OverridesStore**: Local flag override management backed by `UserDefaults` (Swift actor)
- **MemoizationCache**: In-memory cache keyed by flag + environment + context hash; invalidated on config refresh or override change

### Data Flow

1. **Bootstrap**: Load `BuntingConfig.plist` from the app bundle (endpoint URL, public keys, fetch policy)
2. **Fetch**: Download signed configuration from CDN with ETag caching
3. **Verify**: Read compact JWS from `x-bunting-signature` response header; if absent, fetch `<endpoint>.sig`; verify RS256 over exact response bytes
4. **Cache**: Persist verified config and its detached JWS atomically to Application Support
5. **Evaluate**: Resolve flags locally using conditions, tests, and rollouts
6. **Override**: Apply local overrides (highest precedence)

### Evaluation Order

For each flag in the active environment:

1. Check local overrides (highest priority)
2. Iterate variants by ascending `order`:
   - **Conditional**: all conditions pass → return `value`
   - **Test**: the test's conditions pass → bucket user → return the group's value. If the user lands past the groups' total (groups summing to under 100 leave a remainder), lands in a group with no value in this variant, or the test has no groups, the variant is skipped and evaluation continues
   - **Rollout**: all conditions pass → bucket user → return `value` if bucket ≤ percentage
   - **Unrecognized** (a placeholder for a variant this SDK couldn't decode): never matches
3. Return environment default (fallback)

First match wins.

### Config Decoding

The SDK decodes `config.json` by the v1 wire contract shared with the admin and every other Bunting SDK (the admin's `docs/config-artifact-spec.md`, "Decoding rules", is the reference):

- **One bad entry never rejects the artifact.** A flag with an unknown type, a missing environment, a `default` of the wrong type, or `variants` that isn't an array is skipped, and its accessors return the call-site default. A malformed variant becomes a placeholder that never matches; a variant without an integer `order` is dropped. A condition with an unknown type or operator, or non-string `values`, never matches. A malformed test or rollout is dropped, and variants referencing it never match. Unknown keys are ignored.
- **Only the header is strict.** Invalid JSON, a `schema_version` other than `1`, a missing `config_version` or `app_identifier`, a `published_at` that isn't an ISO 8601 UTC instant, or a `flags`/`tests`/`rollouts` container that isn't an object rejects the artifact, and the SDK keeps its cached or bundled config.
- **Values decode by the flag's declared type**, never by their JSON shape: `bool` is a JSON boolean; `int` is a whole JSON number (`2.0` is `2`); `double` is any finite number (`3` is `3.0`); `string` is any string, verbatim; `date` is an ISO 8601 UTC instant on a real calendar date with 0 to 3 fraction digits (`2026-07-02T10:00:04Z`, `2026-07-02T10:00:04.796Z`); `json` is a string holding JSON text, verbatim (never a raw object or array).

Each skipped, dropped or unrecognized entry is logged once per decode. To inspect them yourself, call `BuntingConfiguration.decode(artifact:)`, which returns the configuration plus a `ConfigDecodingIssue` for each, or throws `ConfigArtifactRejection`.

### Config Fallback Chain

On fetch failure, signature verification failure, or a verified artifact the decoder rejects:

1. Last successfully verified cached config (Application Support). The persisted JWS (`config_v1.json.sig`) is re-verified over the exact cached bytes on every load; a missing or invalid signature, or a cache the decoder rejects, deletes the cache
2. Bundled seed `BuntingConfig.json` (if present in app bundle)
3. Code-provided default values

**Migration note**: installs upgrading from a version without signature persistence have no `config_v1.json.sig` alongside the existing cache. On first launch after upgrading, the existing cache is discarded (no signature to re-verify against) and the SDK falls back to the bundled seed until the startup refresh restores a verified cache.

### Bucketing Algorithm

Deterministic bucketing for tests and rollouts:

1. Concatenate `salt:localID` (e.g., `"unique-salt:550E8400-..."`)
2. Compute SHA-256 hash of UTF-8 bytes
3. Take first 8 bytes as unsigned big-endian UInt64
4. Return `(value % 100) + 1` → bucket 1–100

The same `(salt, localID)` pair always produces the same bucket. Changing the salt re-randomises enrollment.

## Strongly-Typed Accessors (Codegen)

The `BuntingCodegenPlugin` build tool plugin generates type-safe accessors from a bundled `BuntingConfig.json`. Accessors use `/`-delimited namespaces and snake_case → camelCase conversion:

```swift
// Generated from flag key "store/use_new_paywall_design"
Bunting.shared.store.useNewPaywallDesign  // Bool, synchronous
```

Fetch the seed config using the command plugin:

```bash
swift package plugin fetch-config
```

The build plugin runs automatically, and the generated accessors compile in Swift 6 language mode with or without MainActor default isolation. What it does with problem input:

- **Missing or invalid seed**: generates a fallback file with no typed accessors. The build succeeds and string-based access keeps working.
- **Unknown `type`, or a development `default` that doesn't match the declared type**: that flag is skipped with a build warning; the rest still generate.
- **Name collisions**: two keys that map to the same Swift identifier (`a/b_c` and `a/b/c` both become `bC`), or a flag named like an existing `Bunting` property, fail the build with an error naming both. This is the only case where codegen fails the build.

See [Plugins reference](docs/plugins.md) for the full rules.

## Testing

Run unit tests:

```bash
swift test
```

Tests cover:
- Deterministic bucketing algorithm
- Condition evaluation (platform, device class, version, region, language, reserved/custom attributes)
- Flag resolution, evaluator/memoization/overrides, and config decoding
- Config store transport, caching, and fallback; JWS signature verification
- Codegen output and the `bunting-cli`/`bunting-codegen` executables, including compiling generated code against the library in Swift 6 mode with and without MainActor default isolation (`CodegenCompileTests`)
- **Conformance**: `Tests/BuntingTests/ConformanceRunnerTests.swift` runs a vendored bundle of cross-language test vectors (bucketing, evaluation, fingerprint, signature, bootstrap, decoding) generated by the admin from its own reference implementation. Passing this suite is the completion gate for the v1 wire contract; the runner pins the bundle version it certifies (currently `2026-10-17.2`). Sync the bundle after admin changes with `rm -rf Tests/BuntingTests/Conformance && cp -R ../bunting-admin/conformance Tests/BuntingTests/Conformance`, then bump `ConformanceRunnerTests.bundleVersion`.
- **CLI**: `CLITests.swift` runs the built `bunting-cli` binary against a BSD-socket `LocalFixtureServer` on `127.0.0.1`, so network-touching CLI tests are CI-safe on GitHub Actions runners (`.github/workflows/swift.yml`).

## Security

### Signature Verification

The publisher writes two artifacts: `<app>/config.json` and `<app>/config.json.sig` (a detached JWS, RFC 7797 `b64:false`, over the exact bytes of `config.json`). Clients check for the compact JWS in the `x-bunting-signature` response header on the `config.json` response first; if absent, they fetch `config.json.sig` from the same path. Raw S3/MinIO serving with the `.sig` file is fully supported; CDN header injection is an optimization that saves one request.

Verification flow:

1. Admin backend signs `config.json` with an RS256 private key
2. SDK reads the compact JWS from the `x-bunting-signature` response header, or fetches `<endpoint>.sig` if the header is absent
3. RS256 signature verified offline using the matching public key (looked up by `kid`)
4. On success, the config and its JWS are persisted to Application Support; on failure, the response is discarded and the cached config is retained

The persisted JWS is re-verified over the exact cached bytes on every cache load. A missing or failing re-verification deletes the cache and falls through to the bundled seed.

`signatureVerified` is `true` only when the active configuration's JWS was cryptographically verified in this process — a fresh fetch or a re-verified cache load. It is `false` for the bundled seed (whose integrity story is verification at fetch time by `bunting-cli` plus the app bundle's code signature) and while nothing is loaded. Use `configSource` (`.fetched`, `.cache`, `.seed`) to distinguish the origin of the active configuration.

### Key Rotation

Multiple public keys supported via `kid` for zero-downtime rotation:

```xml
<key>public_keys</key>
<array>
    <dict>
        <key>kid</key>
        <string>key-2025-01</string>
        <key>pem</key>
        <string>... new public key ...</string>
    </dict>
    <dict>
        <key>kid</key>
        <string>key-2024-12</string>
        <key>pem</key>
        <string>... old public key ...</string>
    </dict>
</array>
```

Publish with both keys in the plist, rotate the signing key in the admin backend, then remove the old key in a subsequent app release.

### Privacy

- Local ID stored in iCloud Keychain (survives reinstall)
- Never transmitted to any server
- Used only for deterministic bucketing
- Resettable via `resetIdentity()`

## Performance

- **Flag lookup**: < 2µs (memoized), < 100µs (cold)
- **Config parse**: < 25ms for 5K flags
- **Memory**: < 5MB typical

## Limitations (v1)

- No real-time updates (periodic polling only)
- No built-in analytics or exposure tracking
- No server-side evaluation
- Apple platforms only

## Documentation

| Document | Description |
|---|---|
| [GettingStarted](Sources/Bunting/Bunting.docc/GettingStarted.md) | Step-by-step setup and first flag access |
| [UnderstandingVariants](Sources/Bunting/Bunting.docc/UnderstandingVariants.md) | Conditional, test, and rollout variant types |
| [ABTesting](Sources/Bunting/Bunting.docc/ABTesting.md) | Running multi-group experiments |
| [GradualRollouts](Sources/Bunting/Bunting.docc/GradualRollouts.md) | Percentage-based feature deployment |
| [Architecture](docs/architecture.md) | Component overview, concurrency model, evaluation engine |
| [Plugins reference](docs/plugins.md) | FetchConfigPlugin and BuntingCodegenPlugin reference |
| [Example/](Example/README.md) | Complete iOS demo app with debug panel |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Build gate, doc-comment expectations, DocC generation |
| [CHANGELOG.md](CHANGELOG.md) | Version history |

Generate full API documentation locally:

```bash
swift package generate-documentation --target Bunting
```

### Companion resources

- **Admin UI**: [BenjaminBriggs/Bunting-Admin](https://github.com/BenjaminBriggs/Bunting-Admin) — the web interface for authoring and publishing flag configurations
- **Config artifact spec**: `docs/config-artifact-spec.md` in the admin repo — the canonical contract between the admin backend and this SDK

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for build requirements, doc-comment expectations,
and how to run the DocC build locally.

## License

MIT — see [LICENSE](LICENSE).

## Support

For issues and questions, open an issue in the main Bunting repository.
