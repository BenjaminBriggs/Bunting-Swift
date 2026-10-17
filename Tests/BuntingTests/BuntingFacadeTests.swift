import Foundation
import Testing

@testable import Bunting

/// Facade-level coverage of the `Bunting` class itself, enabled by
/// `Bunting.preview(...)` (no plist, Keychain, UserDefaults, or network) and
/// the never-trapping `Bunting.shared` fallback.
///
/// Serialized because `Bunting.shared` is process-global state.
@MainActor
@Suite("Bunting facade", .serialized)
struct BuntingFacadeTests {

    private func makeConfiguration() -> BuntingConfiguration {
        let message = Flag(
            type: .string,
            description: nil,
            development: EnvironmentConfig(default: .string("dev-value"), variants: []),
            beta: EnvironmentConfig(default: .string("beta-value"), variants: []),
            production: EnvironmentConfig(default: .string("prod-value"), variants: [])
        )
        let enabled = Flag(
            type: .boolean,
            description: nil,
            development: EnvironmentConfig(default: .boolean(true), variants: []),
            beta: EnvironmentConfig(default: .boolean(true), variants: []),
            production: EnvironmentConfig(default: .boolean(true), variants: [])
        )
        return BuntingConfiguration(
            configVersion: "2026-07-02.1",
            flags: ["greeting/message": message, "feature/enabled": enabled]
        )
    }

    @Test("preview instance resolves configured values without any backing stores")
    func previewResolvesConfiguredValues() {
        let bunting = Bunting.preview(configuration: makeConfiguration())
        #expect(bunting.string("greeting/message", default: "fallback") == "dev-value")
        #expect(bunting.bool("feature/enabled", default: false) == true)
        #expect(bunting.configVersion == "2026-07-02.1")
        #expect(bunting.configSource == .seed)
        #expect(bunting.signatureVerified == false)
    }

    @Test("preview environment parameter selects that environment's values")
    func previewEnvironmentSelection() {
        let bunting = Bunting.preview(
            configuration: makeConfiguration(), environment: .production)
        #expect(bunting.string("greeting/message", default: "fallback") == "prod-value")
    }

    @Test("preview without a configuration serves call-site defaults")
    func previewUnconfiguredServesDefaults() {
        let bunting = Bunting.preview()
        #expect(bunting.string("greeting/message", default: "fallback") == "fallback")
        #expect(bunting.configVersion == nil)
        #expect(bunting.configSource == nil)
    }

    @Test("preview overrides win over configured values and never touch UserDefaults")
    func previewOverridesWinAndDoNotPersist() async {
        let key = "bunting.overrides"
        let before = UserDefaults.standard.dictionary(forKey: key)

        let bunting = Bunting.preview(
            configuration: makeConfiguration(),
            overrides: ["greeting/message": .string("overridden")]
        )
        #expect(bunting.string("greeting/message", default: "fallback") == "overridden")

        bunting.setOverride("feature/enabled", value: false)
        #expect(bunting.bool("feature/enabled", default: true) == false)
        bunting.clearOverride("feature/enabled")
        #expect(bunting.bool("feature/enabled", default: false) == true)

        // Give any (incorrectly scheduled) persistence task a chance to run.
        for _ in 0..<10 { await Task.yield() }
        let after = UserDefaults.standard.dictionary(forKey: key)
        #expect(
            NSDictionary(dictionary: before ?? [:]) == NSDictionary(dictionary: after ?? [:]))
    }

    @Test("preview refresh is a no-op and resetIdentity rotates in memory without throwing")
    func previewRefreshAndResetIdentity() async throws {
        let bunting = Bunting.preview(configuration: makeConfiguration())
        await bunting.refresh()
        #expect(bunting.configVersion == "2026-07-02.1")
        #expect(bunting.configSource == .seed)

        let idBefore = bunting.localID
        try await bunting.resetIdentity()
        #expect(bunting.localID != idBefore)
    }

    @Test("test-variant bucketing is deterministic for the same preview identity")
    func previewBucketingIsDeterministic() {
        let variant = Variant(
            type: .test,
            order: 0,
            value: nil,
            values: ["control": .string("A"), "treatment": .string("B")],
            conditions: nil,
            test: "cta_test",
            rollout: nil
        )
        let envConfig = EnvironmentConfig(default: .string("default"), variants: [variant])
        let flag = Flag(
            type: .string, description: nil,
            development: envConfig, beta: envConfig, production: envConfig)
        let test = Test(
            name: "cta_test", description: nil, type: "test", salt: "salt-1",
            conditions: [],
            groups: [
                TestGroup(name: "control", percentage: 50),
                TestGroup(name: "treatment", percentage: 50),
            ])
        let config = BuntingConfiguration(
            configVersion: "2026-07-02.1",
            flags: ["store/cta": flag],
            tests: ["cta_test": test]
        )

        let id = UUID()
        let first = Bunting.preview(configuration: config, localID: id)
        let second = Bunting.preview(configuration: config, localID: id)
        let value = first.string("store/cta", default: "default")
        #expect(value == second.string("store/cta", default: "default"))
        #expect(value == "A" || value == "B")
    }

    @Test("the SDK's own preview fixture resolves under the preview factory")
    func previewSampleFixtureResolves() {
        let bunting = Bunting.preview(configuration: .previewSample)
        #expect(bunting.configuration?.flags.isEmpty == false)
        #expect(bunting.int("store/max_cart_items", default: 0) == 20)
    }

    @Test("shared never traps without BuntingConfig.plist and serves defaults")
    func sharedFallsBackWithoutPlist() async {
        // The test host has no BuntingConfig.plist in Bundle.main, so this
        // exercises the unconfigured fallback path (previously a `try!` trap).
        let shared = Bunting.shared
        #expect(shared.bool("missing/flag", default: true) == true)
        #expect(shared.string("missing/flag", default: "fallback") == "fallback")
        #expect(shared.configVersion == nil)
        #expect(shared.publishedAt == nil)
        #expect(shared.configSource == nil)
        #expect(shared.signatureVerified == false)

        // No backing store: must return without fetching, hanging, or crashing.
        await shared.refresh()
        #expect(shared.configVersion == nil)

        // Overrides stay live on the fallback instance. No awaits between the
        // calls below so the async priming task can't interleave on MainActor.
        shared.setOverride("missing/flag", value: false)
        #expect(shared.bool("missing/flag", default: true) == false)
        shared.clearOverride("missing/flag")
        #expect(shared.bool("missing/flag", default: true) == true)
    }
}
