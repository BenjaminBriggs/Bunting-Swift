# Bunting Swift SDK — AI Assistant Guide

Bunting is a self-hosted feature flag system for Apple and Android apps; this is the Apple SDK. This SDK fetches a
signed JSON config artifact from a CDN, verifies it offline using RS256, caches it on
disk, and evaluates all flags locally with no server round-trips at read time.

**See [README.md](README.md) for the overview, and https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/installation/ for usage.**

## Source tree

```
Sources/
  Bunting/              # Core SDK library
    Models/             # Config, Flag, Variant, Condition data types
    Evaluation/         # FlagEvaluator (stateless), ConditionEvaluator, MemoizationCache
    Storage/            # ConfigStore (actor), OverridesStore (actor)
    Identity/           # BuntingIdentity (actor): device-only Keychain UUID, not synchronizable
    SwiftUI/            # BuntingInfoView, BuntingDebugView, EnvironmentValues
    Generated/          # Base types (BuntingPaths, FlagDescriptor) the codegen plugin extends
    Support/            # Logging
  BuntingVerify/        # JWS/RS256 signature verification — shared by Bunting and bunting-cli
  bunting-cli/          # Executable: fetches config.json from backend (used by FetchConfigPlugin)
  bunting-codegen/      # Executable: generates typed Swift accessors from config JSON

Plugins/
  FetchConfigPlugin/    # Command plugin — wraps bunting-cli; run via `swift package --allow-writing-to-package-directory --allow-network-connections all fetch-config`
  BuntingCodegenPlugin/ # Build tool plugin — wraps bunting-codegen; runs automatically at build time

Tests/
  BuntingTests/         # Unit tests: bucketing, condition evaluation, config store
                        # transport/caching/fallback, JWS signature verification, config
                        # fingerprint, test/rollout evaluation, decoding alignment, core
                        # evaluator/memoization/overrides/facade, codegen, CLI
                        # Conformance/ — vendored cross-language test vectors (bucketing,
                        # evaluation, fingerprint, signature, bootstrap, decoding) generated
                        # by the admin; ConformanceRunnerTests.swift is the v1 wire contract
                        # completion gate and pins the bundle version. Sync from the admin's committed
                        # bundle as CONTRIBUTING.md "Conformance bundle" shows, then bump
                        # `bundleVersion`.
                        # CLITests.swift exercises the built `bunting-cli` binary against a
                        # BSD-socket LocalFixtureServer on 127.0.0.1 (CI-safe on GitHub
                        # Actions runners; see .github/workflows/swift.yml).

Example/
  BuntingExample.xcodeproj
  BuntingExample/       # iOS demo app
  README.md             # Example app walkthrough

docs/
  architecture.md       # Concurrency model, evaluation engine, caching, memoization
```

## Dev commands

```bash
swift build                                   # Build all targets
swift test                                    # Run unit tests
swift package --allow-writing-to-package-directory --allow-network-connections all fetch-config  # Download and verify the seed config
swift package generate-documentation --target Bunting  # Build DocC
```

## Documentation

Product documentation lives on the docs site, not in this repository: https://benjaminbriggs.github.io/Bunting-Documentation/latest/ (source: https://github.com/BenjaminBriggs/Bunting-Documentation, usually checked out at `../bunting-documentation`). It is the single source of truth for platforms, environments, flag types, signing, the bootstrap plist, the fallback chain, the wire contract, and every SDK guide (installation, reading flags, codegen and plugins, debugging, advanced use). Don't restate those facts here, in READMEs or in code comments; link to the page with an absolute `/latest/` URL instead. Never link out of this repository with a relative path (`../docs/...`).

This repository keeps only this file, `README.md` (front door), `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `docs/architecture.md` (internals for contributors), the Example READMEs, and the DocC API reference in `Sources/Bunting/Bunting.docc`.

When a change is user-facing (anything someone using or running Bunting could notice), update the docs in the same piece of work:

1. Find the page to update in https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/writing-docs/#which-page-to-update.
2. Open a pull request in Bunting-Documentation and link it in this pull request's **Docs** section; link this pull request from the docs one. If nobody could notice the change, tick **No docs needed** and say why.
3. The **Docs gate** check enforces this and fact-checks the docs against this repository (the package URL and version in install snippets, minimum platforms, the conformance bundle version, and every link to the site). Run the same check locally: `python3 ../bunting-documentation/scripts/check_facts.py --docs ../bunting-documentation --swift . --scope swift`.

## Key conventions

**Synchronous flag accessors** — `bool/string/int/double/date/jsonData(key:default:)` are
`@MainActor` synchronous. Never add `await` to a flag read. Only `refresh()` and
`resetIdentity()` are `async`. Override methods (`setOverride`, `clearOverride`,
`clearAllOverrides`) and status properties (`configVersion`, `publishedAt`,
`signatureVerified`, `configSource`, `localID`) are also synchronous.

**Concurrency model** — `Bunting` is a `@MainActor @Observable` class. Internal components
(`ConfigStore`, `OverridesStore`, `BuntingIdentity`) are Swift actors. Flag reads operate
from `@MainActor` in-memory snapshots primed at startup — there is no actor hop at read time.

**Codegen behavior is documented** in [Typed Accessors & Plugins](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/codegen/#buntingcodegenplugin): which flags
get accessors, the fallback when the seed is missing, and the one build failure (name
collisions). Keep the code and that page in step. Implementation notes: the fallback file
extends the library's `BuntingPaths` (it never redeclares library types); generated
namespace structs are `@MainActor`, and `CodegenCompileTests` compiles the output with and
without MainActor default isolation.

**No force-unwraps in production paths** — use guarded unwraps or provide defaults.

**Evaluation and bucketing are the wire contract**, defined in [Config Artifact](https://benjaminbriggs.github.io/Bunting-Documentation/latest/reference/config-artifact/) and pinned by the conformance bundle. Don't change them except through [Changing the Wire Contract](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/changing-the-contract/).

**watchOS**: no foreground notification observer — call `refresh()` manually if needed.
