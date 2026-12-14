# Getting Started with Bunting

Configure the SDK and read your first flag.

## Overview

This article shows the two calls every app makes. Adding the package, getting `BuntingConfig.plist` from the admin, and every `configure` option are covered on the documentation site, in the [Swift quickstart](https://benjaminbriggs.github.io/Bunting-Documentation/latest/getting-started/swift-quickstart/) and [Installation & Configuration](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/installation/).

## Configure

Call ``Bunting/configure(environment:context:keychainAccessGroup:customAttributes:)`` once, early, before anything reads ``Bunting/shared``. The environment is always explicit:

```swift
import Bunting
import SwiftUI

@main
struct MyApp: App {
    init() {
        do {
            #if DEBUG
            try Bunting.configure(environment: .development)
            #else
            try Bunting.configure(environment: .production)
            #endif
        } catch {
            // BuntingConfig.plist is missing or malformed.
        }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

## Read Flags

Reads are synchronous and take a call-site default:

```swift
if Bunting.shared.bool("store/use_new_paywall_design", default: false) {
    // Show the new paywall.
}
```

The other accessors are ``Bunting/string(_:default:)``, ``Bunting/int(_:default:)``, ``Bunting/double(_:default:)``, ``Bunting/date(_:default:)`` and ``Bunting/jsonData(_:)``. When each returns its default, and the typed accessors the build plugin generates, are covered in [Reading Flags](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/reading-flags/) and [Typed Accessors & Plugins](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/codegen/).

## Next Steps

- [Overrides, Debug UI & Testing](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/debugging/): ``BuntingDebugView``, overrides and SwiftUI previews
- [Events, Identity & Advanced](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/advanced/): ``BuntingEventsDelegate``, device identity, fingerprints and caching
- [Flags & Variants](https://benjaminbriggs.github.io/Bunting-Documentation/latest/concepts/flags-and-variants/): how conditional, test and rollout variants decide a value
