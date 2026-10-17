# Bunting Swift Package Plugins

The Bunting SDK includes two Swift Package Manager plugins to streamline your development workflow. Both plugins work with Swift packages and Xcode projects.

## Quick Start

### 1. Fetch Latest Configuration

Right-click on your package in Xcode → **Bunting** → **Fetch Config**

Or from command line:
```bash
swift package plugin fetch-config
```

This downloads the latest configuration from your backend and saves it as `BuntingConfig.json`.

### 2. Generate Typed Accessors

This happens automatically during builds once you have a `BuntingConfig.json` file in your project.

**Note:** The codegen plugin is **optional**. If `BuntingConfig.json` is not found, the build will succeed and generate no typed accessors. You can still use string-based flag access without it.

The plugin generates strongly-typed Swift accessors from your flag definitions.

## Plugin Details

### FetchConfigPlugin (Command Plugin)

**Purpose**: Download and verify configuration from your backend

**How to use**:
- In Xcode: Right-click project → Bunting → Fetch Config
- Command line: `swift package plugin fetch-config`

**Requirements**:
- `BuntingConfig.plist` in your project (with endpoint URL and public keys)

**What it does**:
1. Locates your `BuntingConfig.plist`
2. Fetches `config.json` from the configured endpoint
3. Reads the compact JWS from the `x-bunting-signature` response header; if absent, fetches `<endpoint>.sig`
4. Verifies the RS256 signature over the exact fetched bytes
5. Saves the verified config to `BuntingConfig.json` (only written after verification succeeds)

---

### BuntingCodegenPlugin (Build Tool Plugin)

**Purpose**: Generate strongly-typed flag accessors at compile time

**How to use**: Runs automatically during builds

**Requirements**:
- `BuntingConfig.json` in your project root (optional - see Fallback Mode below)

**Fallback Mode**:

A missing or invalid seed never fails your build. If `BuntingConfig.json` is missing, isn't valid JSON, or has no `flags` object, the plugin generates a minimal fallback file that:
- Extends the library's `BuntingPaths` with an empty `allFlags` list (it does not redeclare any library type)
- Contains no flag-specific accessors
- Allows your code to compile even if typed accessors aren't available yet

This means:
✅ Builds succeed without a seed
✅ Easy onboarding - typed flags work as soon as you add config
⚠️ Compilation errors if you try to use non-existent flag paths (e.g., `\.store.myFlag`)

To enable typed accessors, simply add `BuntingConfig.json` and rebuild.

**Skipped flags**:

Flag values are interpreted by the flag's declared `type`, never by their shape. A flag is skipped (no accessor is generated, the rest of the seed still is) and the tool prints a `warning:` naming the flag when:
- its `type` isn't one of `bool`, `string`, `int`, `double`, `date`, `json`
- its development `default` is missing, `null`, or doesn't match the declared type: `bool` needs a JSON boolean; `int` a JSON number with no fractional part (`2.0` and `1e3` count) within ±(2^53 - 1); `double` any finite JSON number; `string` a JSON string; `json` a JSON string holding the JSON text (a raw object or array is invalid); and `date` a UTC instant in the form `2026-01-01T00:00:00Z`, optionally with 1 to 3 fractional-second digits, naming a real calendar date and time in years 0001 to 9999 (UTC offsets like `+01:00`, date-only strings, year `0000`, `24:00`, second `60`, and dates like Feb 30 are invalid)
- it uses the legacy `defaultValue` or `defaultdefault` key instead of `default`

Skipped flags are also listed in the header comment of the generated file.

**When codegen fails the build**:

Only when two generated names collide. Distinct keys can map to the same Swift identifier, for example `promo/end_date` and `promo/end/date` both become `promo.endDate`, and a root-level `store` flag clashes with a `store/...` namespace. A generated property also can't reuse the name of an existing `Bunting` property such as `shared` or `environment`, because it would shadow it in your module. Silently dropping one of the flags would be worse than failing, so the tool prints an `error:` naming both keys and exits non-zero. Rename one of the flags to fix it.

**Naming rules**:
- The first `/` segment is the namespace; root-level keys (no `/`) become properties directly on `Bunting`
- Deeper segments are flattened into the property name: `a/b/c` becomes `a.bC`
- `snake_case` becomes `camelCase`; only ASCII letters and digits are kept
- Swift keywords are backticked (`` `default` ``) and names starting with a digit get a `_` prefix (`3d/touch` becomes `_3d.touch`)

**What it generates**:

Given this flag definition:
```json
{
  "flags": {
    "store/use_new_paywall_design": {
      "type": "bool",
      "development": { "default": false, "variants": [] },
      "beta": { "default": true, "variants": [] },
      "production": { "default": false, "variants": [] }
    }
  }
}
```

Generates (abridged):
```swift
extension Bunting {
    /// Namespace for 'store' flags
    var store: StoreNamespace {
        StoreNamespace(self)
    }

    @MainActor
    struct StoreNamespace {
        private let _bunting: Bunting

        init(_ bunting: Bunting) {
            self._bunting = bunting
        }

        /// Flag key: `store/use_new_paywall_design`
        /// Type: `bool`
        var useNewPaywallDesign: Bool {
            _bunting.bool("store/use_new_paywall_design", default: false)
        }
    }
}

extension BuntingPaths {
    /// Descriptor namespace for 'store' flags
    var store: StoreNamespace {
        StoreNamespace()
    }

    struct StoreNamespace {
        /// Flag key: `store/use_new_paywall_design`
        var useNewPaywallDesign: FlagDescriptor<Bool> {
            FlagDescriptor(key: "store/use_new_paywall_design", defaultValue: false) { bunting in
                bunting.bool("store/use_new_paywall_design", default: false)
            }
        }
    }

    /// Every generated flag, for rendering current values in debug UI.
    var allFlags: [FlagListItem] { ... }
}
```

The accessors on `Bunting` are main-actor isolated, like the rest of `Bunting`'s flag API, so the generated file compiles in Swift 6 language mode whether or not your target uses MainActor default isolation. The `BuntingPaths` descriptors can be built anywhere; their `resolve` closure runs on the main actor. Generated declarations are `internal` to the target the plugin runs on.

**Benefits**:
- Type safety at compile time
- Xcode autocomplete for all flags
- Refactor flags safely
- Clear documentation of defaults

**Note:** The default baked into each generated accessor comes from the seed's
**development** environment value for that flag, not the environment the app runs in.
Date defaults are baked as `Date(timeIntervalSince1970:)` literals. JSON descriptors
default to `nil`, since `jsonData(_:)` takes no default. These generated defaults are a
last resort: at runtime, `Bunting.shared` always evaluates flags against the fetched
config for the configured environment, and the compile-time default is only used if no
config (fetched, cached, or seed) is available at all.

## Workflow

### Initial Setup

1. Create `BuntingConfig.plist` with your backend endpoint and public keys
2. Run **Fetch Config** plugin
3. Build your project (codegen runs automatically)
4. Use typed accessors in your code

### During Development

```swift
// Instead of string keys:
let enabled = Bunting.shared.bool("store/use_new_paywall_design", default: false)

// Use typed accessors:
let enabled = Bunting.shared.store.useNewPaywallDesign
```

### Before Release

1. Run **Fetch Config** to get latest production flags
2. The downloaded `BuntingConfig.json` becomes your app's seed configuration
3. Bundle it with your app for offline-first support

## Underlying Tools

The plugins use two command-line executables:

### bunting-cli

Fetches configuration from your backend, verifies the signature, decodes it with the SDK's
own decoder, and writes the output only after both succeed. Entries the SDK would skip or
never match (an unknown flag type, a malformed variant, and so on) are printed as warnings;
an artifact the SDK would reject outright is not saved.

```bash
bunting-cli /path/to/BuntingConfig.plist [output-path]
```

Exit codes: `1` usage/plist/file-system error, `2` network error, `3` signature missing or failed, `4` the SDK would reject the config (invalid JSON or header).

### bunting-codegen

Generates Swift code from configuration.

```bash
bunting-codegen /path/to/BuntingConfig.json /path/to/output.swift
```

## Troubleshooting

### "BuntingConfig.plist not found"

Ensure your plist file is in one of these locations:
- Project root
- `Resources/` directory
- `Example/BuntingExample/` directory

### "BuntingConfig.json not found" or Invalid Config

**Your builds will still succeed.** The codegen plugin automatically generates a fallback file when the config is missing or invalid.

To enable strongly-typed flag accessors, you have two options:

**Option 1: Fetch from backend (Recommended)**
- In Xcode: Right-click project → **Bunting** → **Fetch Config**
- Command line: `swift package plugin fetch-config`

**Option 2: Create manually**
- Download config from your Bunting admin panel
- Save as `BuntingConfig.json` in project root or app target directory

**During fallback mode:**
- Use string-based flag access: `Bunting.shared.bool("my/flag", default: false)`
- Don't use `@BuntingFlag` property wrapper (will cause compile errors for non-existent paths)
- Check build logs for: `Generated fallback accessors`

### A flag has no typed accessor

The flag was skipped. The build log has a `warning:` line naming the flag and the reason (unknown `type`, or a development `default` that is missing or doesn't match the declared type), and the generated file's header comment lists every skipped flag. Fix the flag in the admin, re-fetch the seed, and rebuild. See **Skipped flags** above for the exact rules.

### Build fails with a "Swift identifier" error

Two flag keys map to the same Swift name in one scope, or a flag maps to the name of an existing `Bunting` property. The `error:` line names both keys and the identifier. Rename one of the flags; codegen won't pick one for you.

### Generated code not updating

1. Clean build: Product → Clean Build Folder (⇧⌘K)
2. Rebuild project

### Signature verification failed

Check that:
- Public keys in `BuntingConfig.plist` match your backend's signing keys
- The backend either injects the compact JWS in the `x-bunting-signature` response header, or serves a sibling `<endpoint>.sig` file at the same path
- Configuration endpoint is accessible

## CI/CD Integration

```bash
# Fetch latest config in your build pipeline
swift package plugin fetch-config

# Build normally - codegen runs automatically
swift build
```

## Learn More

- [Plugin Implementation Details](../Plugins/README.md)
- [WWDC 2022: Create Swift Package plugins](https://developer.apple.com/videos/play/wwdc2022/110359/)
- [WWDC 2022: Meet Swift Package plugins](https://developer.apple.com/videos/play/wwdc2022/110401/)
