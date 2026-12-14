# ``Bunting``

A self-hosted, offline-first feature flag SDK for Apple platforms with typed accessors and signed configuration.

## Overview

Bunting evaluates feature flags locally on iOS, macOS, watchOS, tvOS and visionOS. It downloads a signed `config.json` from your CDN, verifies the signature on the device with public keys bundled in your app, and serves flag values synchronously. Without a network connection it falls back to its last verified cache and then to the seed config bundled with the app.

- **Self-hosted**: you run the admin that authors, signs and publishes flags.
- **Offline-first**: flags resolve without a network connection.
- **Signed**: every downloaded or cached config is verified (JWS, RS256) before it is used. The bundled seed is verified when `fetch-config` downloads it.
- **Typed**: the `BuntingCodegenPlugin` build plugin generates accessors from your seed config.
- **Observable**: ``Bunting/Bunting`` is `@Observable`, so SwiftUI views update when the config refreshes.

This catalog is the API reference. Guides for installation, codegen, overrides, the debug UI, identity and caching are on the [Bunting documentation site](https://benjaminbriggs.github.io/Bunting-Documentation/latest/developers/). Flags, variants, A/B tests and rollouts are explained in [Concepts](https://benjaminbriggs.github.io/Bunting-Documentation/latest/concepts/).

## Topics

### Essentials

- <doc:GettingStarted>
- ``Bunting/Bunting``
- ``BuntingEnvironment``
- ``EvaluationContext``

### Flag Access

- ``Bunting/bool(_:default:)``
- ``Bunting/string(_:default:)``
- ``Bunting/int(_:default:)``
- ``Bunting/double(_:default:)``
- ``Bunting/date(_:default:)``
- ``Bunting/jsonData(_:)``
- ``BuntingFlag``

### Configuration & Setup

- ``Bunting/configure(environment:context:keychainAccessGroup:customAttributes:)``
- ``Bunting/shared``
- ``Bunting/refresh()``
- ``Bunting/setEnvironment(_:)``

### Testing & Debugging

- ``Bunting/setOverride(_:value:)``
- ``Bunting/clearOverride(_:)``
- ``Bunting/clearAllOverrides()``
- ``Bunting/getAllOverrides()``
- ``Bunting/preview(configuration:environment:context:overrides:localID:customAttributes:)``
- ``BuntingDebugView``
- ``BuntingInfoView``

### Status

- ``Bunting/userFingerprint``
- ``Bunting/configSource``
- ``Bunting/signatureVerified``
- ``ConfigSource``

### Variants

- ``Variant``
- ``VariantType``
- ``Condition``
- ``Test``
- ``Rollout``

### Configuration Models

- ``BuntingConfiguration``
- ``Flag``
- ``EnvironmentConfig``
- ``FlagValue``
- ``FlagType``

### Decoding

- ``BuntingConfiguration/decode(artifact:)``
- ``BuntingConfiguration/DecodeResult``
- ``ConfigDecodingIssue``
- ``ConfigArtifactRejection``

### Events & Observability

- ``BuntingEventsDelegate``
- ``Bunting/eventsDelegate``

### Identity & Security

- ``Bunting/localID``
- ``Bunting/resetIdentity()``
- ``Bunting/cachedLocalID``
