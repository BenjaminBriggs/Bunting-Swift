# Contributing to Bunting Swift SDK

## Prerequisites

- Swift 6.0+
- Xcode 16+
- iOS 18 / macOS 15 / watchOS 11 / tvOS 18 / visionOS 2 SDK (for platform targets)

## Build and test gate

All contributions must pass the full test suite before review:

```bash
swift build
swift test
```

No pull request will be merged with build errors or failing tests.

## Doc-comment expectations

Every public type, method, and property requires a `///` doc comment. The bar is set
by the existing comments in `Sources/Bunting/Models/Variant.swift` and `Flag.swift` —
match that depth and style:

- One-line summary on the first line.
- Blank `///` line, then detail paragraphs if the behavior is non-obvious.
- `/// - Parameter name:` / `/// - Returns:` / `/// - Throws:` as appropriate.
- A `/// ## Example` code block for any API that has a non-trivial call site.
- No doc comment on properties whose names are entirely self-explanatory
  (e.g., an internal helper with 5 lines of context). When in doubt, add one.

Run the DocC build locally to confirm your comments render correctly (see below).

## Generating DocC documentation

```bash
swift package generate-documentation --target Bunting
```

The output is an `.doccarchive` in `.build/plugins/Swift-DocC/outputs/`. Open it with
Xcode's **Product → Build Documentation** workflow, or serve it with:

```bash
swift package --disable-sandbox preview-documentation --target Bunting
```

For details on the DocC article and tutorial format used in
`Sources/Bunting/Bunting.docc/`, see the
[DocC documentation](https://www.swift.org/documentation/docc/).

## Adding a new public API

1. Add the implementation in the appropriate file under `Sources/Bunting/`.
2. Write `///` doc comments (see above).
3. Add unit tests in `Tests/BuntingTests/`.
4. Run `swift build && swift test`.
5. Document it on the [docs site](https://benjaminbriggs.github.io/Bunting-Documentation/latest/) in a companion pull request: [Which page to update](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/writing-docs/#which-page-to-update) says where. The `///` comments are its API reference; DocC articles only point to the site.

## Plugins

The SDK ships two SPM plugins. Before modifying them, read
[Typed Accessors & Plugins](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/swift/codegen/) for an overview of each plugin's purpose, inputs, and
expected outputs.

Plugin executables live in:
- `Sources/bunting-cli/` — used by `FetchConfigPlugin`
- `Sources/bunting-codegen/` — used by `BuntingCodegenPlugin`

Test plugin changes by running the plugin against the example app:

```bash
swift package --allow-writing-to-package-directory --allow-network-connections all fetch-config
swift build
```

## Conformance bundle

`Tests/BuntingTests/Conformance/` is a vendored copy of the admin's conformance bundle, and the conformance tests are the contract gate: they prove this SDK decodes configs, evaluates flags, buckets devices, computes fingerprints, verifies signatures and reads bootstrap documents exactly like the admin's reference implementation. The bundle version is pinned in `ConformanceRunnerTests.bundleVersion` (`Tests/BuntingTests/ConformanceRunnerTests.swift`).

- **Never edit the vectors**, not even to make a test pass. A failing case means this SDK and the reference disagree: fix the implementation, or change the contract in the admin through [Changing the Wire Contract](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/changing-the-contract/).
- **To move to a new bundle**, re-sync the whole directory from the admin's committed bundle rather than copying single files (copying the working tree would pick up uncommitted edits and the admin's ignored private test key). With the admin checked out next to this repository as `bunting-admin`, at the commit to vendor (normally an up-to-date `main`):

  ```bash
  git -C ../bunting-admin archive -o "${TMPDIR:-/tmp}/conformance.tar" HEAD conformance && rm -rf Tests/BuntingTests/Conformance && mkdir Tests/BuntingTests/Conformance && tar -xf "${TMPDIR:-/tmp}/conformance.tar" --strip-components=1 -C Tests/BuntingTests/Conformance
  ```

  Then update `bundleVersion` and run `swift test`. The full procedure is in [Vendor the bundle into each SDK](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/changing-the-contract/#5-vendor-the-bundle-into-each-sdk).

## Pull requests

Work on a branch and open a pull request against `main`. The template asks for:

- **What changed**, and why.
- **Docs**: a link to the companion docs pull request, or **No docs needed** with the reason. When a change is user-facing, [Which page to update](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/writing-docs/#which-page-to-update) says where it goes; link the docs pull request from this one, and this one from the docs pull request by its full URL.
- **Checks**: `swift build` and `swift test` pass, and `CHANGELOG.md` is updated for user-facing changes.

The CI and **Docs gate** checks must pass before merge. The Docs gate also fact-checks the docs against this repository (the package URL and version in install snippets, minimum platforms, the conformance bundle version, and every link to the site). Run the same check locally, with the docs checked out next to this repository as `bunting-documentation`:

```bash
python3 ../bunting-documentation/scripts/check_facts.py --docs ../bunting-documentation --swift . --scope swift
```

## Changelog

[`CHANGELOG.md`](CHANGELOG.md) follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Add an entry under `[Unreleased]` for every user-facing change, in the matching section (`Added`, `Changed`, `Fixed` or `Known issues`). Start the entry with `**BREAKING**:` when existing apps must change code or will behave differently. Write it for someone upgrading the SDK, not as a commit message.

## Releasing

Swift Package Manager resolves versions from git tags, so a tag is the release.

1. In a pull request to `main`, move the `CHANGELOG.md` entries from **Unreleased** under the new version, and update the `from:` version in `README.md`'s install snippet. Its companion docs pull request adds the version to the [Compatibility](https://benjaminbriggs.github.io/Bunting-Documentation/latest/reference/compatibility/) release matrix, which the **Docs gate** check requires, and updates the `from:` version in the docs' install snippets. Merge both.
2. Tag the merge commit with the bare version and push it: `git tag 1.0.0 && git push origin 1.0.0`.
3. Create a GitHub release from the tag with that version's `CHANGELOG.md` section.

A product release spans all four repositories; the order of operations is in [Releasing Bunting](https://benjaminbriggs.github.io/Bunting-Documentation/latest/contributing/releasing/).

## Code style

- Swift 6 strict concurrency (`@Sendable`, `@MainActor`, actor isolation) throughout.
- `bool == false` rather than `!bool`.
- Use `os.Logger` (via `BuntingLog`) rather than `print`.
- No force-unwraps in production paths; use `guard`/`if let`/`try?` with graceful fallbacks.
- Match the surrounding file's comment density and naming conventions.
