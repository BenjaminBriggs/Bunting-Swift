import Foundation
import Testing

@testable import Bunting

/// Focused coverage of the v1 wire contract's decoding rules: a strict header
/// (rejection), tolerant entries (C1), and values typed by the flag's declared
/// type (C2). The conformance bundle's `decoding` set pins the same behaviour
/// end to end; these tests name each rule on its own.
@Suite("Wire contract decoding")
struct WireContractDecodingTests {

    private let conditional = """
        { "type": "conditional", "order": 1, "value": true,
          "conditions": [ { "type": "platform", "operator": "in", "values": ["ios"] } ] }
        """

    private func issues(_ result: BuntingConfiguration.DecodeResult) -> [String] {
        result.issues.map { "\($0.kind.rawValue) \($0.path)" }
    }

    // MARK: - Header (strict)

    @Test(
        "A malformed header rejects the artifact",
        arguments: [
            (
                "\"schema_version\": 1, \"published_at\": \"2026-10-17T00:00:00Z\", \"app_identifier\": \"a\"",
                "missing config_version"
            ),
            (
                "\"schema_version\": 1, \"config_version\": \"\", \"published_at\": \"2026-10-17T00:00:00Z\", \"app_identifier\": \"a\"",
                "missing config_version"
            ),
            (
                "\"schema_version\": 1, \"config_version\": \"v\", \"published_at\": \"2026-10-17T00:00:00Z\"",
                "missing app_identifier"
            ),
            (
                "\"schema_version\": 1, \"config_version\": \"v\", \"published_at\": \"2026-10-17\", \"app_identifier\": \"a\"",
                "published_at is not an ISO-8601 UTC instant"
            ),
            (
                "\"schema_version\": 1, \"config_version\": \"v\", \"published_at\": \"2026-10-17T00:00:00+01:00\", \"app_identifier\": \"a\"",
                "published_at is not an ISO-8601 UTC instant"
            ),
        ])
    func malformedHeaderRejects(header: String, reason: String) {
        #expect(throws: ConfigArtifactRejection(reason: reason)) {
            try BuntingConfiguration.decode(artifact: ArtifactJSON.make(header: header))
        }
    }

    @Test("Invalid JSON and a non-object top level reject the artifact")
    func invalidJSONRejects() {
        #expect(throws: ConfigArtifactRejection(reason: "not valid JSON")) {
            try BuntingConfiguration.decode(artifact: Data("{\"schema_version\":1,".utf8))
        }
        #expect(throws: ConfigArtifactRejection(reason: "top level is not an object")) {
            try BuntingConfiguration.decode(artifact: Data("[]".utf8))
        }
    }

    @Test("Containers that aren't objects reject the artifact")
    func nonObjectContainersReject() {
        #expect(throws: ConfigArtifactRejection(reason: "flags must be an object")) {
            try BuntingConfiguration.decode(artifact: ArtifactJSON.make(flags: "[]"))
        }
        #expect(throws: ConfigArtifactRejection(reason: "tests must be an object")) {
            try BuntingConfiguration.decode(artifact: ArtifactJSON.make(tests: "[]"))
        }
        #expect(throws: ConfigArtifactRejection(reason: "rollouts must be an object")) {
            try BuntingConfiguration.decode(artifact: ArtifactJSON.make(rollouts: "\"none\""))
        }
    }

    @Test("tests and rollouts may be absent or null; unknown keys are ignored")
    func optionalContainersAndUnknownKeys() throws {
        let absent = try BuntingConfiguration.decode(artifact: ArtifactJSON.make(tests: nil, rollouts: nil))
        let null = try BuntingConfiguration.decode(artifact: ArtifactJSON.make(tests: "null", rollouts: "null"))
        #expect(absent.configuration.tests.isEmpty && absent.configuration.rollouts.isEmpty)
        #expect(null.isLossless && absent.isLossless)

        let flag = """
            { "type": "bool", "owner": "team-a",
              "development": { "default": false, "future": 1 },
              "beta": { "default": false },
              "production": { "default": false, "variants": [
                { "type": "conditional", "order": 1, "value": true, "weight": 3,
                  "conditions": [ { "id": "c1", "type": "platform", "operator": "in", "values": ["ios"] } ] } ] } }
            """
        let result = try BuntingConfiguration.decode(
            artifact: ArtifactJSON.make(
                flags: "{ \"f\": \(flag) }",
                header: """
                    "schema_version": 1, "config_version": "v", "published_at": "2026-10-17T00:00:00.123Z",
                    "app_identifier": "a", "future_top_level_field": { "anything": true }
                    """))
        #expect(result.isLossless, "\(result.issues)")
        #expect(result.configuration.flags["f"]?.production.variants.count == 1)
    }

    @Test("The Decodable conformance applies the same contract and rejection")
    func decodableMatchesDecodeArtifact() throws {
        let data = ArtifactJSON.make(
            flags: "{ \"ok\": \(ArtifactJSON.flag(type: "int", default: "2.0")), \"bad\": \(ArtifactJSON.flag(type: "color", default: "\"red\"")) }")
        let decoded = try JSONDecoder().decode(BuntingConfiguration.self, from: data)
        #expect(decoded.flags.keys.sorted() == ["ok"])
        #expect(decoded.flags["ok"]?.production.default == .integer(2))

        #expect(throws: ConfigArtifactRejection(reason: "flags must be an object")) {
            try JSONDecoder().decode(BuntingConfiguration.self, from: ArtifactJSON.make(flags: "null"))
        }
    }

    // MARK: - C1: a bad flag is skipped, never the artifact

    @Test(
        "A flag that can't be decoded is skipped and the rest decode",
        arguments: [
            ("unknown type", ArtifactJSON.flag(type: "color", default: "\"red\""), "unknown flag type \"color\""),
            ("not an object", "\"bool\"", "not an object"),
            (
                "missing environment",
                "{ \"type\": \"bool\", \"development\": { \"default\": false }, \"production\": { \"default\": false } }",
                "flags[\"f\"].beta is missing or not an object"
            ),
            (
                "default of the wrong type", ArtifactJSON.flag(type: "int", default: "\"5\""),
                "flags[\"f\"].development.default is not a valid int"
            ),
            (
                "null default", ArtifactJSON.flag(type: "string", default: "null"),
                "flags[\"f\"].development.default is not a valid string"
            ),
            (
                "variants not an array",
                ArtifactJSON.flag(type: "bool", environment: "{ \"default\": false, \"variants\": {} }"),
                "flags[\"f\"].development.variants must be an array"
            ),
        ])
    func undecodableFlagIsSkipped(label: String, flag: String, reason: String) throws {
        let result = try BuntingConfiguration.decode(
            artifact: ArtifactJSON.make(
                flags: "{ \"f\": \(flag), \"ok\": \(ArtifactJSON.flag(type: "bool", default: "true")) }"))

        #expect(result.configuration.flags.keys.sorted() == ["ok"], "\(label)")
        #expect(result.issues == [ConfigDecodingIssue(kind: .skippedFlag, path: "flags[\"f\"]", reason: reason)])
    }

    @Test("A skipped flag reports only the skip, not the issues inside it")
    func skippedFlagHidesInnerIssues() throws {
        let flag = """
            { "type": "bool",
              "development": { "default": false, "variants": [ { "type": "geo_fence", "order": 1 } ] },
              "beta": { "default": "nope" },
              "production": { "default": false } }
            """
        let result = try ArtifactJSON.decode(flag: flag)
        #expect(issues(result) == ["skipped_flag flags[\"f\"]"])
    }

    @Test("A skipped flag's accessor returns the call-site default")
    @MainActor
    func skippedFlagServesCallSiteDefault() throws {
        let configuration = try ArtifactJSON.decode(flag: ArtifactJSON.flag(type: "int", default: "2.5"))
            .configuration
        let bunting = Bunting.preview(configuration: configuration)
        #expect(bunting.int("f", default: 7) == 7)
    }

    // MARK: - C1: bad variants become placeholders or are dropped

    @Test(
        "A malformed variant is kept as an unrecognized placeholder at its order",
        arguments: [
            ("{ \"type\": \"geo_fence\", \"order\": 2, \"value\": true }", "unknown variant type \"geo_fence\""),
            ("{ \"order\": 2, \"value\": true }", "unknown variant type \"undefined\""),
            ("{ \"type\": \"conditional\", \"order\": 2, \"value\": \"yes\" }", "value is not a valid bool"),
            ("{ \"type\": \"conditional\", \"order\": 2 }", "value is not a valid bool"),
            (
                "{ \"type\": \"conditional\", \"order\": 2, \"value\": true, \"conditions\": {} }",
                "conditions must be an array"
            ),
            ("{ \"type\": \"rollout\", \"order\": 2, \"value\": true }", "missing rollout reference"),
            ("{ \"type\": \"rollout\", \"order\": 2, \"rollout\": \"r\", \"value\": 1 }", "value is not a valid bool"),
            ("{ \"type\": \"test\", \"order\": 2, \"values\": { \"a\": true } }", "missing test reference"),
            ("{ \"type\": \"test\", \"order\": 2, \"test\": \"t\", \"values\": [] }", "values must be an object"),
            (
                "{ \"type\": \"test\", \"order\": 2, \"test\": \"t\", \"values\": { \"a\": true, \"b\": \"no\" } }",
                "group \"b\" value is not a valid bool"
            ),
        ])
    func malformedVariantBecomesPlaceholder(variant: String, reason: String) throws {
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "bool", default: "false", variants: "[\(conditional), \(variant)]"))

        let variants = try #require(result.configuration.flags["f"]?.production.variants)
        #expect(variants.map(\.type) == [.conditional, .unrecognized])
        #expect(variants.map(\.order) == [1, 2])
        // One issue per environment (all three share the variant list).
        #expect(result.issues.count == 3)
        #expect(
            result.issues.first
                == ConfigDecodingIssue(
                    kind: .unrecognizedVariant, path: "flags[\"f\"].development.variants[1]", reason: reason))
    }

    @Test(
        "A variant without an integer order is dropped",
        arguments: [
            "{ \"type\": \"conditional\", \"value\": true }",
            "{ \"type\": \"conditional\", \"order\": 1.5, \"value\": true }",
            "{ \"type\": \"conditional\", \"order\": \"1\", \"value\": true }",
            "\"conditional\"",
        ])
    func variantWithoutIntegerOrderIsDropped(variant: String) throws {
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "bool", default: "false", variants: "[\(variant)]"))

        #expect(result.configuration.flags["f"]?.production.variants.isEmpty == true)
        #expect(result.issues.map(\.kind) == [.droppedVariant, .droppedVariant, .droppedVariant])
    }

    @Test("An order written as 2.0 is the integer 2")
    func wholeNumberOrderIsKept() throws {
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(
                type: "bool", default: "false",
                variants: "[{ \"type\": \"conditional\", \"order\": 2.0, \"value\": true }]"))
        #expect(result.configuration.flags["f"]?.production.variants.map(\.order) == [2])
        #expect(result.isLossless)
    }

    // MARK: - C1: bad conditions fail closed

    @Test(
        "A condition this SDK can't understand is kept as unrecognized",
        arguments: [
            ("{ \"type\": \"moon_phase\", \"operator\": \"in\", \"values\": [\"full\"] }", "unknown condition type \"moon_phase\""),
            ("{ \"type\": \"platform\", \"operator\": \"matches_regex\", \"values\": [\"ios\"] }", "unknown operator \"matches_regex\""),
            ("{ \"type\": \"build_number\", \"operator\": \"equals\", \"values\": [100] }", "values must be an array of strings"),
            ("{ \"type\": \"platform\", \"operator\": \"in\" }", "values must be an array of strings"),
            ("{ \"type\": \"unrecognized\", \"operator\": \"in\", \"values\": [] }", "unknown condition type \"unrecognized\""),
            ("[\"platform\"]", "not an object"),
        ])
    func unknownConditionIsUnrecognized(condition: String, reason: String) throws {
        let variant = "{ \"type\": \"conditional\", \"order\": 1, \"value\": true, \"conditions\": [\(condition)] }"
        let result = try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "bool", default: "false", variants: "[\(variant)]"))

        let decoded = try #require(result.configuration.flags["f"]?.production.variants.first)
        #expect(decoded.type == .conditional)
        #expect(decoded.conditions == [Condition.unrecognized])
        #expect(
            result.issues.first
                == ConfigDecodingIssue(
                    kind: .unrecognizedCondition,
                    path: "flags[\"f\"].development.variants[0].conditions[0]", reason: reason))
    }

    // MARK: - C1: malformed tests and rollouts are dropped

    @Test(
        "A malformed test is dropped",
        arguments: [
            ("{ \"groups\": [ { \"name\": \"a\", \"percentage\": 50 } ] }", "missing salt"),
            ("{ \"salt\": \"s\", \"groups\": {} }", "groups must be an array"),
            ("{ \"salt\": \"s\", \"groups\": [ { \"percentage\": 50 } ] }", "every group needs a name"),
            ("{ \"salt\": \"s\", \"groups\": [ { \"name\": \"\", \"percentage\": 50 } ] }", "every group needs a name"),
            (
                "{ \"salt\": \"s\", \"groups\": [ { \"name\": \"a\", \"percentage\": 12.5 } ] }",
                "group \"a\" percentage must be an integer from 0 to 100"
            ),
            (
                "{ \"salt\": \"s\", \"groups\": [ { \"name\": \"a\", \"percentage\": 101 } ] }",
                "group \"a\" percentage must be an integer from 0 to 100"
            ),
            (
                "{ \"salt\": \"s\", \"groups\": [ { \"name\": \"a\", \"percentage\": 10 }, { \"name\": \"a\", \"percentage\": 10 } ] }",
                "duplicate group \"a\""
            ),
            (
                "{ \"salt\": \"s\", \"groups\": [ { \"name\": \"a\", \"percentage\": 60 }, { \"name\": \"b\", \"percentage\": 60 } ] }",
                "group percentages sum to 120, more than 100"
            ),
            ("{ \"salt\": \"s\", \"conditions\": {} }", "conditions must be an array"),
            ("\"t\"", "not an object"),
        ])
    func malformedTestIsDropped(test: String, reason: String) throws {
        let result = try BuntingConfiguration.decode(artifact: ArtifactJSON.make(tests: "{ \"t\": \(test) }"))
        #expect(result.configuration.tests.isEmpty)
        #expect(result.issues == [ConfigDecodingIssue(kind: .droppedTest, path: "tests[\"t\"]", reason: reason)])
    }

    @Test("A groupless test and a test with unrecognized preconditions are kept")
    func grouplessTestIsKept() throws {
        let tests = """
            { "groupless": { "salt": "s" },
              "guarded": { "salt": "s", "conditions": [ { "type": "moon_phase", "operator": "in", "values": [] } ],
                           "groups": [ { "name": "a", "percentage": 100 } ] } }
            """
        let result = try BuntingConfiguration.decode(artifact: ArtifactJSON.make(tests: tests))
        #expect(result.configuration.tests["groupless"]?.groups == nil)
        #expect(result.configuration.tests["guarded"]?.conditions == [Condition.unrecognized])
        #expect(issues(result) == ["unrecognized_condition tests[\"guarded\"].conditions[0]"])
    }

    @Test(
        "A malformed rollout is dropped",
        arguments: [
            ("{ \"salt\": \"s\", \"percentage\": 150 }", "percentage must be an integer from 0 to 100"),
            ("{ \"salt\": \"s\", \"percentage\": 12.5 }", "percentage must be an integer from 0 to 100"),
            ("{ \"salt\": \"s\", \"percentage\": -1 }", "percentage must be an integer from 0 to 100"),
            ("{ \"salt\": \"s\" }", "percentage must be an integer from 0 to 100"),
            ("{ \"percentage\": 50 }", "missing salt"),
            ("{ \"salt\": \"s\", \"percentage\": 50, \"conditions\": \"ios\" }", "conditions must be an array"),
        ])
    func malformedRolloutIsDropped(rollout: String, reason: String) throws {
        let result = try BuntingConfiguration.decode(artifact: ArtifactJSON.make(rollouts: "{ \"r\": \(rollout) }"))
        #expect(result.configuration.rollouts.isEmpty)
        #expect(
            result.issues == [ConfigDecodingIssue(kind: .droppedRollout, path: "rollouts[\"r\"]", reason: reason)])
    }

    @Test("A test or rollout without a name takes its key; percentage 0 and 100 are valid")
    func testAndRolloutNamesAndBounds() throws {
        let result = try BuntingConfiguration.decode(
            artifact: ArtifactJSON.make(
                tests: "{ \"t\": { \"salt\": \"s\", \"groups\": [ { \"name\": \"a\", \"percentage\": 0 } ] } }",
                rollouts: "{ \"off\": { \"salt\": \"s\", \"percentage\": 0 }, \"on\": { \"salt\": \"s\", \"percentage\": 100.0 } }"
            ))
        #expect(result.isLossless)
        #expect(result.configuration.tests["t"]?.name == "t")
        #expect(result.configuration.rollouts["off"]?.percentage == 0)
        #expect(result.configuration.rollouts["on"]?.percentage == 100)
    }

    // MARK: - C2: values decode by declared type

    @Test(
        "Valid values decode by the declared type",
        arguments: [
            ("bool", "true", FlagValue.boolean(true)),
            ("int", "42", .integer(42)),
            ("int", "2.0", .integer(2)),
            ("int", "-9007199254740991", .integer(-9_007_199_254_740_991)),
            ("double", "3", .double(3)),
            ("double", "1.5", .double(1.5)),
            ("string", "\"[Beta] Hi\"", .string("[Beta] Hi")),
            ("string", "\"{not json}\"", .string("{not json}")),
            ("string", "\"2026-01-01T00:00:00Z\"", .string("2026-01-01T00:00:00Z")),
            ("string", "\"42\"", .string("42")),
            ("json", "\"42\"", .json("42")),
            ("json", "\"\\n{\\\"a\\\":1}\"", .json("\n{\"a\":1}")),
            ("json", "\"{\\\"sections\\\":[\\\"home\\\"]}\"", .json("{\"sections\":[\"home\"]}")),
            ("date", "\"2026-07-02T10:00:04Z\"", .date(Date(timeIntervalSince1970: 1_782_986_404))),
            ("date", "\"2028-02-29T00:00:00Z\"", .date(Date(timeIntervalSince1970: 1_835_395_200))),
            ("date", "\"1969-12-31T23:59:59Z\"", .date(Date(timeIntervalSince1970: -1))),
        ])
    func validValueDecodes(type: String, wire: String, expected: FlagValue) throws {
        #expect(try ArtifactJSON.decodedDefault(type: type, value: wire) == expected)
    }

    @Test(
        "Fractional-second dates keep up to millisecond precision",
        arguments: [
            ("\"2026-07-02T10:00:04.5Z\"", 1_782_986_404.5),
            ("\"2026-07-02T10:00:04.79Z\"", 1_782_986_404.79),
            ("\"2026-07-02T10:00:04.796Z\"", 1_782_986_404.796),
        ])
    func fractionalDateDecodes(wire: String, seconds: Double) throws {
        let date = try #require(try ArtifactJSON.decodedDefault(type: "date", value: wire)?.dateValue)
        #expect(abs(date.timeIntervalSince1970 - seconds) < 0.0005)
    }

    @Test(
        "A value that doesn't match the declared type is invalid (the flag is skipped)",
        arguments: [
            ("bool", "1"), ("bool", "\"true\""), ("bool", "null"),
            ("int", "2.5"), ("int", "\"2\""), ("int", "9007199254740992"), ("int", "1e400"), ("int", "true"),
            ("double", "\"1.5\""), ("double", "1e400"), ("double", "false"),
            ("string", "5"), ("string", "[\"a\"]"),
            ("json", "{ \"sections\": [\"home\"] }"), ("json", "[1, 2]"), ("json", "42"),
            ("date", "\"2026-07-02\""), ("date", "\"2026-07-02T00:00:00+01:00\""),
            ("date", "\"2026-07-02T00:00:00.123456Z\""), ("date", "\"2026-07-02T00:00:00.Z\""),
            ("date", "\"2026-02-29T00:00:00Z\""), ("date", "\"2026-02-30T00:00:00Z\""),
            ("date", "\"2026-04-31T00:00:00Z\""), ("date", "\"2026-13-01T00:00:00Z\""),
            ("date", "\"2026-00-10T00:00:00Z\""), ("date", "\"2026-07-00T00:00:00Z\""),
            ("date", "\"2026-07-02T24:00:00Z\""), ("date", "\"2026-07-02T23:60:00Z\""),
            ("date", "\"2026-06-30T23:59:60Z\""), ("date", "\"0000-01-01T00:00:00Z\""),
            ("date", "\"2026-07-02t00:00:00Z\""), ("date", "\"2026-07-02T00:00:00z\""),
            ("date", "\" 2026-07-02T00:00:00Z\""), ("date", "1782986404"),
        ])
    func mistypedValueIsInvalid(type: String, wire: String) throws {
        #expect(try ArtifactJSON.decodedDefault(type: type, value: wire) == nil)
    }
}
