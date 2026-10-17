import Foundation
import Testing

@testable import Bunting

/// Direct coverage of `BuntingConfiguration`/`Flag`/`EnvironmentConfig`
/// decoding: the single `default` key (C4), optional-field defaults, and a full
/// artifact round-trip exercising every flag type plus a test and a rollout.
@Suite("BuntingConfiguration Decoding")
struct BuntingConfigurationDecodingTests {

    // MARK: - Only `default` exists (C4)

    @Test(
        "Legacy and misspelled default keys are not defaults: the flag is skipped",
        arguments: ["defaultValue", "defaultdefault"])
    func legacyDefaultKeysSkipTheFlag(key: String) throws {
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "bool", environment: "{ \"\(key)\": true, \"variants\": [] }"))

        #expect(result.configuration.flags["f"] == nil)
        #expect(result.issues.map(\.kind) == [.skippedFlag])
        #expect(result.issues.first?.reason == "flags[\"f\"].development.default is not a valid bool")
    }

    @Test("Standard 'default' key is used even when a legacy key is also present")
    func standardKeyIgnoresLegacyKeys() throws {
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(
                type: "string",
                environment: "{ \"default\": \"standard\", \"defaultValue\": \"legacy\", \"variants\": [] }"))

        #expect(result.configuration.flags["f"]?.production.default == .string("standard"))
        #expect(result.isLossless)
    }

    @Test("The Example app's bundled seed decodes losslessly")
    func exampleSeedDecodesLosslessly() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let seed = packageRoot.appendingPathComponent("Example/BuntingExample/BuntingConfig.json")
        let result = try BuntingConfiguration.decode(artifact: Data(contentsOf: seed))

        #expect(result.isLossless, "\(result.issues)")
        #expect(result.configuration.flags["store/use_new_paywall_design"]?.beta.default == .boolean(true))
    }

    // MARK: - Missing optional fields default correctly

    @Test("EnvironmentConfig with missing or null variants decodes as an empty array")
    func missingVariantsDefaultsToEmptyArray() throws {
        let missing = try ArtifactJSON.decode(flag: ArtifactJSON.flag(type: "int", environment: "{ \"default\": 1 }"))
        let null = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "int", environment: "{ \"default\": 1, \"variants\": null }"))

        #expect(missing.configuration.flags["f"]?.production.variants.isEmpty == true)
        #expect(null.configuration.flags["f"]?.production.variants.isEmpty == true)
        #expect(missing.isLossless && null.isLossless)
    }

    @Test("Flag with missing description and deprecated fields defaults correctly")
    func flagMissingOptionalFieldsDefaultsCorrectly() throws {
        let flag = try #require(
            try ArtifactJSON.decode(flag: ArtifactJSON.flag(type: "bool", default: "false"))
                .configuration.flags["f"])
        #expect(flag.description == nil)
        #expect(flag.deprecated == false)
    }

    @Test("Flag with explicit deprecated: true decodes correctly")
    func flagExplicitDeprecatedTrueDecodes() throws {
        let json = """
            {
                "type": "bool",
                "deprecated": true,
                "development": { "default": false, "variants": [] },
                "beta": { "default": false, "variants": [] },
                "production": { "default": false, "variants": [] }
            }
            """
        let flag = try #require(try ArtifactJSON.decode(flag: json).configuration.flags["f"])
        #expect(flag.deprecated == true)
    }

    // MARK: - Full artifact round-trip

    @Test("Full artifact round-trip decodes every flag type plus a test and a rollout")
    func fullArtifactRoundTrip() throws {
        let json = Data(
            """
            {
                "schema_version": 1,
                "config_version": "2026-07-01.1",
                "published_at": "2026-07-01T00:00:00Z",
                "app_identifier": "test-app",
                "flags": {
                    "feature/bool_flag": {
                        "type": "bool",
                        "description": "A boolean flag",
                        "development": { "default": false, "variants": [] },
                        "beta": { "default": false, "variants": [] },
                        "production": { "default": false, "variants": [] }
                    },
                    "feature/string_flag": {
                        "type": "string",
                        "description": null,
                        "development": { "default": "hello", "variants": [] },
                        "beta": { "default": "hello", "variants": [] },
                        "production": { "default": "hello", "variants": [] }
                    },
                    "feature/int_flag": {
                        "type": "int",
                        "development": { "default": 7, "variants": [] },
                        "beta": { "default": 7, "variants": [] },
                        "production": { "default": 7, "variants": [] }
                    },
                    "feature/double_flag": {
                        "type": "double",
                        "development": { "default": 1.5, "variants": [] },
                        "beta": { "default": 1.5, "variants": [] },
                        "production": { "default": 1.5, "variants": [] }
                    },
                    "feature/date_flag": {
                        "type": "date",
                        "development": { "default": "2026-01-01T00:00:00Z", "variants": [] },
                        "beta": { "default": "2026-01-01T00:00:00Z", "variants": [] },
                        "production": { "default": "2026-01-01T00:00:00Z", "variants": [] }
                    },
                    "feature/json_flag": {
                        "type": "json",
                        "development": { "default": "{\\"a\\":1}", "variants": [] },
                        "beta": { "default": "{\\"a\\":1}", "variants": [] },
                        "production": { "default": "{\\"a\\":1}", "variants": [] }
                    },
                    "feature/test_flag": {
                        "type": "string",
                        "development": {
                            "default": "control",
                            "variants": [
                                {
                                    "type": "test",
                                    "order": 1,
                                    "value": null,
                                    "values": { "control": "control-value", "treatment": "treatment-value" },
                                    "conditions": null,
                                    "test": "checkout_test",
                                    "rollout": null
                                }
                            ]
                        },
                        "beta": { "default": "control", "variants": [] },
                        "production": { "default": "control", "variants": [] }
                    },
                    "feature/rollout_flag": {
                        "type": "bool",
                        "development": {
                            "default": false,
                            "variants": [
                                {
                                    "type": "rollout",
                                    "order": 1,
                                    "value": true,
                                    "values": null,
                                    "conditions": null,
                                    "test": null,
                                    "rollout": "gradual_rollout"
                                }
                            ]
                        },
                        "beta": { "default": false, "variants": [] },
                        "production": { "default": false, "variants": [] }
                    }
                },
                "tests": {
                    "checkout_test": {
                        "name": "checkout_test",
                        "description": "Checkout CTA test",
                        "type": "test",
                        "salt": "checkout-salt",
                        "conditions": [],
                        "groups": [
                            { "name": "control", "percentage": 50 },
                            { "name": "treatment", "percentage": 50 }
                        ]
                    }
                },
                "rollouts": {
                    "gradual_rollout": {
                        "name": "gradual_rollout",
                        "description": "Gradual rollout of new checkout",
                        "type": "rollout",
                        "salt": "rollout-salt",
                        "conditions": [],
                        "percentage": 20
                    }
                }
            }
            """.utf8)

        let result = try BuntingConfiguration.decode(artifact: json)
        let config = result.configuration

        #expect(result.isLossless, "\(result.issues)")
        #expect(config.schemaVersion == 1)
        #expect(config.configVersion == "2026-07-01.1")
        #expect(config.appIdentifier == "test-app")
        #expect(config.flags.count == 8)

        #expect(config.flags["feature/bool_flag"]?.type == .boolean)
        #expect(config.flags["feature/bool_flag"]?.development.default == .boolean(false))

        #expect(config.flags["feature/string_flag"]?.type == .string)
        #expect(config.flags["feature/string_flag"]?.development.default == .string("hello"))

        #expect(config.flags["feature/int_flag"]?.type == .integer)
        #expect(config.flags["feature/int_flag"]?.development.default == .integer(7))

        #expect(config.flags["feature/double_flag"]?.type == .double)
        #expect(config.flags["feature/double_flag"]?.development.default == .double(1.5))

        #expect(config.flags["feature/date_flag"]?.type == .date)
        guard case .date = config.flags["feature/date_flag"]?.development.default else {
            Issue.record("Expected date_flag default to decode as .date")
            return
        }

        #expect(config.flags["feature/json_flag"]?.type == .json)
        #expect(config.flags["feature/json_flag"]?.development.default == .json("{\"a\":1}"))

        // Test-backed flag
        let testFlag = try #require(config.flags["feature/test_flag"])
        #expect(testFlag.development.variants.count == 1)
        #expect(testFlag.development.variants.first?.type == .test)
        #expect(testFlag.development.variants.first?.test == "checkout_test")

        let checkoutTest = try #require(config.tests["checkout_test"])
        #expect(checkoutTest.salt == "checkout-salt")
        #expect(checkoutTest.groups?.count == 2)
        #expect(checkoutTest.groups?.first?.name == "control")
        #expect(checkoutTest.groups?.first?.percentage == 50)

        // Rollout-backed flag
        let rolloutFlag = try #require(config.flags["feature/rollout_flag"])
        #expect(rolloutFlag.development.variants.first?.type == .rollout)
        #expect(rolloutFlag.development.variants.first?.rollout == "gradual_rollout")

        let gradualRollout = try #require(config.rollouts["gradual_rollout"])
        #expect(gradualRollout.percentage == 20)
        #expect(gradualRollout.salt == "rollout-salt")
    }
}
