import Foundation
import Testing

@testable import Bunting
@testable import BuntingVerify

/// Iterates the vendored conformance bundle produced by the admin's real
/// implementations. Passing this suite defines a correct Bunting client and is
/// the completion gate for the v1 wire contract.
@Suite("Conformance")
struct ConformanceRunnerTests {

    /// The bundle version this SDK is certified against. Re-vendoring a newer
    /// bundle must be a deliberate change here, not a silent file swap.
    static let bundleVersion = "2026-12-19.1"

    private func load(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(
            forResource: name, withExtension: "json", subdirectory: "Conformance"))
        return try Data(contentsOf: url)
    }

    // MARK: Manifest

    /// The bundle's own case counts per set, checked against each decoded set below so
    /// a truncated or partially-vendored fixture file fails loudly instead of silently
    /// under-testing.
    struct Manifest: Decodable {
        let version: String
        let sets: [String: SetInfo]
        struct SetInfo: Decodable {
            let file: String
            let count: Int
        }
    }

    private func loadManifest() throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: load("manifest"))
    }

    private func expectedCount(_ manifest: Manifest, _ set: String) throws -> Int {
        try #require(manifest.sets[set]?.count, "manifest is missing set \(set)")
    }

    struct VersionedSet: Decodable {
        let version: String
    }

    @Test func manifestMatchesCertifiedBundleVersion() throws {
        let manifest = try loadManifest()
        #expect(manifest.version == Self.bundleVersion)
        #expect(
            Set(manifest.sets.keys)
                == [
                    "bucketing", "evaluation", "fingerprint", "signature", "bootstrap", "decoding",
                    "empty_fields",
                ])
        for (name, info) in manifest.sets {
            let file = try #require(info.file.split(separator: ".").first.map(String.init))
            let set = try JSONDecoder().decode(VersionedSet.self, from: load(file))
            #expect(set.version == Self.bundleVersion, "set \(name) has version \(set.version)")
        }
    }

    // MARK: Bucketing

    struct BucketingSet: Decodable {
        let cases: [Case]
        struct Case: Decodable {
            let salt: String
            let identifier: String
            let bucket: Int
            let swiftApplicable: Bool?
            enum CodingKeys: String, CodingKey {
                case salt, identifier, bucket, swiftApplicable = "swift_applicable"
            }
        }
    }

    @Test func bucketingVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(BucketingSet.self, from: load("bucketing"))
        #expect(set.cases.count == (try expectedCount(manifest, "bucketing")))
        // Per the bundle contract, run every case not explicitly flagged
        // swift_applicable:false. Those are canonical UUID identifiers the SDK can
        // reproduce; the flagged-out cases use non-UUID strings that only the
        // admin's string-hashing reference exercises.
        let applicable = set.cases.filter { $0.swiftApplicable != false }
        #expect(applicable.count >= 100)
        for c in applicable {
            let uuid = try #require(
                UUID(uuidString: c.identifier),
                "swift_applicable case must use a canonical UUID identifier: \(c.identifier)")
            #expect(Bucketing.bucket(salt: c.salt, localID: uuid) == c.bucket)
        }
    }

    // MARK: Evaluation

    struct EvaluationSet: Decodable { let artifact: WireValue; let cases: [EvaluationCase] }

    /// One evaluation vector. `expected_value` stays raw until it can be decoded by
    /// the declared type of the artifact's flag (C2), never by its JSON shape.
    struct EvaluationCase: Decodable {
        let context: VectorContext
        let flagKey: String
        let environment: String
        let expectedValue: WireValue
        let expectedSource: String
        enum CodingKeys: String, CodingKey {
            case context, flagKey = "flag_key", environment
            case expectedValue = "expected_value", expectedSource = "expected_source"
        }
    }
    struct VectorContext: Decodable {
        let platform: String; let deviceClass: String?; let osVersion: String
        let appVersion: String; let buildNumber: String; let deviceModel: String
        let region: String?; let language: String
        let reservedAttributes: [String: String]?; let localID: String
        enum CodingKeys: String, CodingKey {
            case platform, deviceClass = "device_class", osVersion = "os_version"
            case appVersion = "app_version", buildNumber = "build_number"
            case deviceModel = "device_model", region, language
            case reservedAttributes = "reserved_attributes", localID = "local_id"
        }
    }

    /// Shared context builder used by the evaluation and fingerprint sets.
    private func makeContext(_ vc: VectorContext) -> EvaluationContext {
        EvaluationContext(
            platform: vc.platform, osVersion: vc.osVersion,
            appVersion: vc.appVersion, buildNumber: vc.buildNumber,
            deviceModel: vc.deviceModel, region: vc.region,
            language: vc.language, deviceClass: vc.deviceClass,
            reservedAttributes: vc.reservedAttributes ?? [:])
    }

    /// Runs evaluation vectors against `configuration`, decoding each expected value
    /// by the declared type of the flag it reads.
    private func runEvaluations(
        _ cases: [EvaluationCase], configuration: BuntingConfiguration, label: String
    ) throws {
        for c in cases {
            let env = try #require(BuntingEnvironment(rawValue: c.environment))
            let localID = try #require(UUID(uuidString: c.context.localID))
            let flagType = try #require(
                configuration.flags[c.flagKey]?.type, "\(label): flag \(c.flagKey) did not decode")
            let expected = try #require(
                FlagValue(wire: c.expectedValue, type: flagType),
                "\(label): expected_value for \(c.flagKey) is not a valid \(flagType.rawValue)")
            let evaluator = FlagEvaluator(
                configuration: configuration, environment: env,
                context: makeContext(c.context), localID: localID,
                customAttributeResolver: { _ in false })
            let actual = try #require(
                evaluator.evaluate(flagKey: c.flagKey),
                "\(label): no value for flag \(c.flagKey)")
            #expect(actual == expected,
                "\(label): flag \(c.flagKey) [\(c.environment)] expected \(expected) (\(c.expectedSource)), got \(actual)")
        }
    }

    @Test func evaluationVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(EvaluationSet.self, from: load("evaluation"))
        #expect(set.cases.count == (try expectedCount(manifest, "evaluation")))
        let decoded = try ArtifactDecoder.decode(set.artifact)
        #expect(decoded.isLossless, "evaluation artifact must decode losslessly: \(decoded.issues)")
        try runEvaluations(set.cases, configuration: decoded.configuration, label: "evaluation")
    }

    /// An empty context value counts as missing, so a condition on it never matches.
    /// Run exactly like evaluation, passing each empty string through as it is.
    @Test func emptyFieldVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(EvaluationSet.self, from: load("empty_fields"))
        #expect(set.cases.count == (try expectedCount(manifest, "empty_fields")))
        let decoded = try ArtifactDecoder.decode(set.artifact)
        #expect(decoded.isLossless, "empty_fields artifact must decode losslessly: \(decoded.issues)")
        try runEvaluations(set.cases, configuration: decoded.configuration, label: "empty_fields")
    }

    // MARK: Fingerprint (encode direction — the SDK has no fingerprint decoder, so
    // the bundle's `decode_cases` are exercised by decoder-bearing implementers only).

    struct FingerprintSet: Decodable {
        let artifact: WireValue
        let cases: [FingerprintCase]
    }

    struct FingerprintCase: Decodable {
        let context: VectorContext
        let environment: String
        let code: String
    }

    private func expectFingerprint(
        _ c: FingerprintCase, configuration: BuntingConfiguration, label: String
    ) throws {
        let env = try #require(BuntingEnvironment(rawValue: c.environment))
        let localID = try #require(UUID(uuidString: c.context.localID))
        let code = ConfigFingerprint.compute(
            configuration: configuration, environment: env,
            context: makeContext(c.context), localID: localID,
            customAttributeResolver: { _ in false })
        #expect(code == c.code, "\(label): fingerprint [\(c.environment)] expected \(c.code), got \(code)")
    }

    @Test func fingerprintVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(FingerprintSet.self, from: load("fingerprint"))
        #expect(set.cases.count == (try expectedCount(manifest, "fingerprint")))
        let decoded = try ArtifactDecoder.decode(set.artifact)
        #expect(decoded.isLossless, "fingerprint artifact must decode losslessly: \(decoded.issues)")
        for c in set.cases {
            try expectFingerprint(c, configuration: decoded.configuration, label: "fingerprint")
        }
    }

    // MARK: Decoding (the v1 wire contract: tolerant, typed decoding of raw artifacts)

    struct DecodingSet: Decodable {
        let cases: [DecodingCase]
    }

    struct DecodingCase: Decodable {
        let name: String
        let artifactB64: String
        let expected: Expected
        let evaluations: [EvaluationCase]?
        let fingerprint: FingerprintCase?
        enum CodingKeys: String, CodingKey {
            case name, artifactB64 = "artifact_b64", expected, evaluations, fingerprint
        }

        struct Expected: Decodable {
            let accepted: Bool
            let reason: String?
            let flags: [String: ExpectedFlag]?
            let skippedFlags: [String]?
            let tests: [String]?
            let rollouts: [String]?
            enum CodingKeys: String, CodingKey {
                case accepted, reason, flags, tests, rollouts
                case skippedFlags = "skipped_flags"
            }
        }

        struct ExpectedFlag: Decodable {
            let type: String
            let environments: [String: ExpectedEnvironment]
        }

        struct ExpectedEnvironment: Decodable {
            let `default`: WireValue
            let variants: [ExpectedVariant]
        }

        struct ExpectedVariant: Decodable, Equatable, CustomStringConvertible {
            let order: Int
            let kind: String
            var description: String { "\(order):\(kind)" }
        }
    }

    @Test func decodingVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(DecodingSet.self, from: load("decoding"))
        #expect(set.cases.count == (try expectedCount(manifest, "decoding")))
        for c in set.cases {
            try runDecodingCase(c)
        }
    }

    private func runDecodingCase(_ c: DecodingCase) throws {
        let data = try #require(Data(base64Encoded: c.artifactB64), "\(c.name): artifact_b64")

        guard c.expected.accepted else {
            #expect(
                throws: ConfigArtifactRejection(reason: c.expected.reason ?? ""),
                "\(c.name): must be rejected"
            ) {
                try BuntingConfiguration.decode(artifact: data)
            }
            return
        }

        let result = try BuntingConfiguration.decode(artifact: data)
        let configuration = result.configuration
        let expectedFlags = c.expected.flags ?? [:]

        #expect(
            Set(configuration.flags.keys) == Set(expectedFlags.keys),
            "\(c.name): decoded flag keys")
        for (key, expectedFlag) in expectedFlags {
            let flag = try #require(configuration.flags[key], "\(c.name): flag \(key) missing")
            #expect(flag.type.rawValue == expectedFlag.type, "\(c.name): \(key) type")
            #expect(
                Set(expectedFlag.environments.keys) == ["development", "beta", "production"],
                "\(c.name): \(key) environments")
            for (envName, expectedEnv) in expectedFlag.environments {
                let env = try #require(BuntingEnvironment(rawValue: envName))
                let config = flag.config(for: env)
                let expectedDefault = try #require(
                    FlagValue(wire: expectedEnv.default, type: flag.type),
                    "\(c.name): expected default for \(key) is not a valid \(flag.type.rawValue)")
                #expect(config.default == expectedDefault, "\(c.name): \(key) [\(envName)] default")
                let actualVariants = config.variants.map {
                    DecodingCase.ExpectedVariant(order: $0.order, kind: $0.type.rawValue)
                }
                #expect(
                    actualVariants == expectedEnv.variants,
                    "\(c.name): \(key) [\(envName)] variants \(actualVariants) != \(expectedEnv.variants)")
            }
        }

        let skippedFlags = result.issues
            .filter { $0.kind == .skippedFlag }
            .map { $0.path.dropFirst("flags[\"".count).dropLast("\"]".count) }
            .map(String.init)
        #expect(skippedFlags.sorted() == (c.expected.skippedFlags ?? []).sorted(), "\(c.name): skipped flags")
        #expect(
            configuration.tests.keys.sorted() == (c.expected.tests ?? []).sorted(), "\(c.name): tests")
        #expect(
            configuration.rollouts.keys.sorted() == (c.expected.rollouts ?? []).sorted(),
            "\(c.name): rollouts")

        try runEvaluations(c.evaluations ?? [], configuration: configuration, label: c.name)
        if let fingerprint = c.fingerprint {
            try expectFingerprint(fingerprint, configuration: configuration, label: c.name)
        }
    }

    // MARK: Signature

    struct SignatureSet: Decodable {
        let cases: [Case]
        struct Case: Decodable {
            let kind: String
            let configB64: String
            let jws: String
            let verifyKid: String
            let verifyPem: String
            let expectValid: Bool
            enum CodingKeys: String, CodingKey {
                case kind, configB64 = "config_b64", jws
                case verifyKid = "verify_kid", verifyPem = "verify_pem"
                case expectValid = "expect_valid"
            }
        }
    }

    @Test func signatureVectors() throws {
        let manifest = try loadManifest()
        let set = try JSONDecoder().decode(SignatureSet.self, from: load("signature"))
        #expect(set.cases.count == (try expectedCount(manifest, "signature")))
        for c in set.cases {
            let payload = try #require(Data(base64Encoded: c.configB64))
            var didThrow = false
            do {
                try JWSVerifier.verifyDetached(
                    jws: c.jws, payload: payload,
                    publicKeys: [PublicKeyInfo(kid: c.verifyKid, pem: c.verifyPem)])
            } catch {
                didThrow = true
            }
            // valid cases must verify (no throw); every other kind must be rejected.
            #expect(didThrow == (c.expectValid == false), "signature \(c.kind)")
        }
    }

    // MARK: Bootstrap (contract-level: required fields present + endpoint ends in config.json)

    @Test func bootstrapVectors() throws {
        let manifest = try loadManifest()
        let root = try #require(
            try JSONSerialization.jsonObject(with: load("bootstrap")) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(cases.count == (try expectedCount(manifest, "bootstrap")))
        for c in cases {
            let name = (c["name"] as? String) ?? ""
            let expectedValid = (c["valid"] as? Bool) ?? false
            let document = (c["document"] as? [String: Any]) ?? [:]
            let hasIdentifier = (document["app_identifier"] as? String) != nil
            let endpoint = document["endpoint_url"] as? String
            let isValid = hasIdentifier && (endpoint?.hasSuffix("config.json") ?? false)
            #expect(isValid == expectedValid, "bootstrap \(name)")

            // Multi-key documents: the SDK's own bootstrap decoder keeps every key, in order.
            if let expectedKids = c["expected_kids"] as? [String] {
                let documentData = try JSONSerialization.data(withJSONObject: document)
                let bootstrap = try JSONDecoder().decode(BootstrapConfig.self, from: documentData)
                #expect(bootstrap.publicKeys.map(\.kid) == expectedKids, "bootstrap \(name) kids")
            }
        }
        #expect(
            cases.contains { $0["expected_kids"] != nil },
            "bundle must carry at least one expected_kids case")
    }
}
