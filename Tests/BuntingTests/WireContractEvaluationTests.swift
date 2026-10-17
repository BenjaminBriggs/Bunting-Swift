import Foundation
import Testing

@testable import Bunting

/// Focused coverage of how decoded artifacts evaluate under the v1 wire contract:
/// A/B remainders fall through (C3), unrecognized placeholders never match but
/// keep their fingerprint path, and unrecognized conditions fail closed. The
/// fingerprint path functions must mirror evaluation exactly.
@Suite("Wire contract evaluation")
struct WireContractEvaluationTests {

    private func context(region: String = "US") -> EvaluationContext {
        EvaluationContext(
            platform: "ios", osVersion: "18.0", appVersion: "2.5.0", buildNumber: "100",
            deviceModel: "iPhone16,2", region: region, language: "en")
    }

    /// The first fixed identity whose bucket for `salt` satisfies `predicate`.
    private func localID(salt: String, where predicate: (Int) -> Bool) throws -> UUID {
        for index in 0..<10_000 {
            let id = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)))
            if predicate(Bucketing.bucket(salt: salt, localID: id)) {
                return id
            }
        }
        throw CancellationError()
    }

    private func evaluator(
        _ configuration: BuntingConfiguration, localID: UUID, region: String = "US"
    ) -> FlagEvaluator {
        FlagEvaluator(
            configuration: configuration, environment: .production, context: context(region: region),
            localID: localID, customAttributeResolver: { _ in false })
    }

    private func decode(variants: String, tests: String = "{}", rollouts: String = "{}") throws
        -> BuntingConfiguration
    {
        try ArtifactJSON.decode(
            flag: ArtifactJSON.flag(type: "string", default: "\"default\"", variants: variants),
            tests: tests, rollouts: rollouts
        ).configuration
    }

    // MARK: - C3: test remainders fall through

    private let remainderTests = """
        { "t": { "salt": "remainder-salt",
                 "groups": [ { "name": "a", "percentage": 30 }, { "name": "b", "percentage": 30 } ] } }
        """

    private let remainderVariants = """
        [ { "type": "test", "order": 1, "test": "t", "values": { "a": "A", "b": "B" } },
          { "type": "conditional", "order": 2, "value": "next",
            "conditions": [ { "type": "region", "operator": "in", "values": ["US"] } ] } ]
        """

    @Test("A user bucketed past the groups' total falls through to the next variant, then the default")
    func remainderFallsThrough() throws {
        let config = try decode(variants: remainderVariants, tests: remainderTests)
        let inA = try localID(salt: "remainder-salt") { $0 <= 30 }
        let inB = try localID(salt: "remainder-salt") { $0 > 30 && $0 <= 60 }
        let remainder = try localID(salt: "remainder-salt") { $0 > 60 }

        #expect(evaluator(config, localID: inA).evaluate(flagKey: "f") == .string("A"))
        #expect(evaluator(config, localID: inB).evaluate(flagKey: "f") == .string("B"))
        #expect(evaluator(config, localID: remainder).evaluate(flagKey: "f") == .string("next"))
        #expect(evaluator(config, localID: remainder, region: "GB").evaluate(flagKey: "f") == .string("default"))

        // paths: [default, group a, group b, conditional]
        #expect(evaluator(config, localID: inA).pathCount(flagKey: "f") == 4)
        #expect(evaluator(config, localID: inA).resolvePathIndex(flagKey: "f") == 1)
        #expect(evaluator(config, localID: inB).resolvePathIndex(flagKey: "f") == 2)
        #expect(evaluator(config, localID: remainder).resolvePathIndex(flagKey: "f") == 3)
        #expect(evaluator(config, localID: remainder, region: "GB").resolvePathIndex(flagKey: "f") == 0)
    }

    @Test("A user in a group with no value in the variant falls through")
    func groupWithoutValueFallsThrough() throws {
        let tests = """
            { "t": { "salt": "partial-salt",
                     "groups": [ { "name": "with", "percentage": 50 }, { "name": "without", "percentage": 50 } ] } }
            """
        let variants = """
            [ { "type": "test", "order": 1, "test": "t", "values": { "with": "valued" } } ]
            """
        let config = try decode(variants: variants, tests: tests)
        let inWith = try localID(salt: "partial-salt") { $0 <= 50 }
        let inWithout = try localID(salt: "partial-salt") { $0 > 50 }

        #expect(evaluator(config, localID: inWith).evaluate(flagKey: "f") == .string("valued"))
        #expect(evaluator(config, localID: inWithout).evaluate(flagKey: "f") == .string("default"))
        // The valueless group still owns a path; it is just never selected.
        #expect(evaluator(config, localID: inWith).pathCount(flagKey: "f") == 3)
        #expect(evaluator(config, localID: inWith).resolvePathIndex(flagKey: "f") == 1)
        #expect(evaluator(config, localID: inWithout).resolvePathIndex(flagKey: "f") == 0)
    }

    @Test("A groupless test, a missing test, and a test with an unknown precondition never match")
    func testsThatNeverMatch() throws {
        let tests = """
            { "groupless": { "salt": "s" },
              "dropped": { "salt": "s", "groups": [ { "name": "a", "percentage": 60 }, { "name": "b", "percentage": 60 } ] },
              "guarded": { "salt": "s", "groups": [ { "name": "all", "percentage": 100 } ],
                           "conditions": [ { "type": "moon_phase", "operator": "in", "values": ["full"] } ] } }
            """
        let variants = """
            [ { "type": "test", "order": 1, "test": "groupless", "values": { "a": "groupless" } },
              { "type": "test", "order": 2, "test": "dropped", "values": { "a": "dropped" } },
              { "type": "test", "order": 3, "test": "guarded", "values": { "all": "guarded" } } ]
            """
        let config = try decode(variants: variants, tests: tests)
        #expect(config.tests.keys.sorted() == ["groupless", "guarded"])

        for index in 0..<20 {
            let id = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)))
            #expect(evaluator(config, localID: id).evaluate(flagKey: "f") == .string("default"))
            #expect(evaluator(config, localID: id).resolvePathIndex(flagKey: "f") == 0)
        }
        // groupless and dropped tests own no paths; the guarded test owns one.
        #expect(evaluator(config, localID: UUID()).pathCount(flagKey: "f") == 2)
    }

    // MARK: - Placeholders and fail-closed conditions

    @Test("An unrecognized placeholder never matches but occupies one fingerprint path")
    func placeholderKeepsItsPath() throws {
        let variants = """
            [ { "type": "geo_fence", "order": 1, "value": "fenced" },
              { "type": "conditional", "order": 2, "value": 5 },
              { "type": "conditional", "order": 3, "value": "reached" } ]
            """
        let config = try decode(variants: variants)
        let eval = evaluator(config, localID: UUID())

        #expect(config.flags["f"]?.production.variants.map(\.type) == [.unrecognized, .unrecognized, .conditional])
        #expect(eval.evaluate(flagKey: "f") == .string("reached"))
        // paths: [default, placeholder, placeholder, conditional]
        #expect(eval.pathCount(flagKey: "f") == 4)
        #expect(eval.resolvePathIndex(flagKey: "f") == 3)
    }

    @Test("An unrecognized condition fails closed, even under not_in-style intent")
    func unrecognizedConditionFailsClosed() throws {
        let variants = """
            [ { "type": "conditional", "order": 1, "value": "regex",
                "conditions": [ { "type": "custom_attribute", "operator": "regex", "values": ["manufacturer", "apple"] } ] },
              { "type": "conditional", "order": 2, "value": "numeric",
                "conditions": [ { "type": "build_number", "operator": "equals", "values": [100] } ] },
              { "type": "rollout", "order": 3, "rollout": "guarded", "value": "rollout" } ]
            """
        let rollouts = """
            { "guarded": { "salt": "s", "percentage": 100,
                           "conditions": [ { "type": "moon_phase", "operator": "not_in", "values": ["new"] } ] } }
            """
        let config = try decode(variants: variants, rollouts: rollouts)
        let eval = evaluator(config, localID: UUID())

        #expect(eval.evaluate(flagKey: "f") == .string("default"))
        #expect(eval.resolvePathIndex(flagKey: "f") == 0)
    }

    @Test("ConditionEvaluator never matches an unrecognized type or operator")
    func conditionEvaluatorFailsClosed() {
        let evaluator = ConditionEvaluator(context: context(), customAttributeResolver: { _ in true })
        #expect(evaluator.evaluate(.unrecognized) == false)
        #expect(evaluator.evaluate(Condition(type: .platform, values: ["ios"], operator: .unrecognized)) == false)
        #expect(evaluator.evaluate(Condition(type: .appVersion, values: ["1.0"], operator: .unrecognized)) == false)
        #expect(evaluator.evaluate(Condition(type: .buildNumber, values: ["1"], operator: .unrecognized)) == false)
        #expect(evaluator.evaluate(Condition(type: .customAttribute, values: ["x"], operator: .unrecognized)) == false)
        #expect(evaluator.evaluate(Condition(type: .customAttribute, values: ["x"], operator: .custom)) == true)
        #expect(evaluator.evaluateAll([Condition(type: .platform, values: ["ios"], operator: .in), .unrecognized]) == false)
    }
}
