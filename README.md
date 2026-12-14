<div align="center">
  <img src="docs/assets/logotype-swift.png" alt="Bunting Swift SDK" width="400" />
</div>

# Bunting Swift SDK

The Swift client for [Bunting](https://benjaminbriggs.github.io/Bunting-Documentation/), a self-hosted, open-source feature flag and rollout system. The SDK downloads a signed config from your CDN, verifies it on the device, and evaluates flags locally. It keeps working offline from its cache or the bundled seed config.

> [!TIP]
> This README is the short version. The full guides for installing, reading flags, codegen, overrides and the debug UI are on the **[documentation site](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/)**.

## What's in the package

| Product | Kind | Purpose |
|---|---|---|
| `Bunting` | Library | The SDK: configuration, flag evaluation, overrides, `BuntingInfoView` and `BuntingDebugView` |
| `BuntingCodegenPlugin` | Build plugin | Generates typed accessors (`Bunting.shared.store.useNewPaywallDesign`) from the bundled seed config |
| `FetchConfigPlugin` | Command plugin | Downloads and verifies the current config into `BuntingConfig.json` |
| `bunting-cli`, `bunting-codegen` | Executables | The tools the plugins run, usable directly in CI |

## Requirements

- iOS 18+, macOS 15+, watchOS 11+, tvOS 18+ or visionOS 2+
- Swift 6.0+ and Xcode 16+
- A deployed [Bunting admin](https://github.com/BenjaminBriggs/Bunting-Admin) with an app created

## Installation

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/BenjaminBriggs/Bunting-Swift`, and add the `Bunting` library to your app target.

Or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/BenjaminBriggs/Bunting-Swift", from: "1.0.0")
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [.product(name: "Bunting", package: "Bunting-Swift")]
    )
]
```

The package identity comes from the URL, so the `package:` argument is `"Bunting-Swift"`.

## Quick start

1. **Add `BuntingConfig.plist`.** In the dashboard, open your app's **Settings → SDK Integration** tab and download it. Add it to your app target with **Target Membership** checked. It holds your config URL, the public signing keys and the fetch policy.

2. **Configure once, early, with an explicit environment:**

    ```swift
    import Bunting
    import SwiftUI

    @main
    struct MyApp: App {
        init() {
            do {
                try Bunting.configure(environment: .production)
            } catch {
                // BuntingConfig.plist is missing or malformed.
            }
        }

        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }
    ```

3. **Read flags.** Reads are synchronous, and `Bunting` is `@Observable`, so SwiftUI views update when the config refreshes:

    ```swift
    if Bunting.shared.bool("store/use_new_paywall_design", default: false) {
        NewPaywallView()
    }
    ```

The [Swift quickstart](https://benjaminbriggs.github.io/Bunting-Documentation/latest/getting-started/swift-quickstart/) walks through this end to end.

## Documentation

**Guides** (documentation site):

- [Installation & Configuration](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/installation/)
- [Reading Flags](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/reading-flags/)
- [Typed Accessors & Plugins](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/codegen/)
- [Overrides, Debug UI & Testing](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/debugging/)
- [Events, Identity & Advanced](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/advanced/)
- [Concepts](https://benjaminbriggs.github.io/Bunting-Documentation/latest/concepts/) and [Troubleshooting](https://benjaminbriggs.github.io/Bunting-Documentation/latest/reference/troubleshooting/)

**API reference:** the DocC catalog in `Sources/Bunting/Bunting.docc`. Build it locally with:

```bash
swift package generate-documentation --target Bunting
```

**In this repo:**

- [`Example/`](Example/README.md): an iOS demo app using the codegen plugin and the debug views
- [`ExampleLocal/`](ExampleLocal/README.md): an iOS app that runs against a local admin stack
- [`docs/architecture.md`](docs/architecture.md): how the SDK is built inside
- [`CHANGELOG.md`](CHANGELOG.md): version history

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the build and test gate (`swift build`, `swift test`), doc-comment expectations and the DocC build.

## License

MIT. See [LICENSE](LICENSE).
