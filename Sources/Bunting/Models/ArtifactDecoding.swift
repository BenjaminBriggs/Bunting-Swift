import Foundation
import OSLog

/// Why a `config.json` artifact was rejected outright.
///
/// Only the artifact header is strict: invalid JSON, a `schema_version` other
/// than `1`, a missing `config_version` or `app_identifier`, a `published_at`
/// that isn't an ISO-8601 UTC instant, or a `flags`/`tests`/`rollouts`
/// container that isn't an object. A rejected artifact is never activated;
/// the SDK keeps serving its cached or bundled configuration.
public struct ConfigArtifactRejection: Error, Equatable, Sendable, LocalizedError {
    /// A short, human-readable reason (for example `unsupported schema_version 2`).
    public let reason: String

    public init(reason: String) {
        self.reason = reason
    }

    public var errorDescription: String? {
        "Config artifact rejected: \(reason)"
    }
}

/// An entry the decoder skipped, dropped, or could not recognise while
/// decoding an accepted artifact.
///
/// One bad entry never rejects the whole artifact. Each issue names the entry
/// by its path in `config.json` and says what was wrong with it, so a newer
/// artifact read by an older SDK degrades visibly instead of silently.
public struct ConfigDecodingIssue: Equatable, Sendable, CustomStringConvertible {
    /// What happened to the entry.
    public enum Kind: String, Sendable, CaseIterable {
        /// The flag was left out; its accessors return the call-site default.
        case skippedFlag = "skipped_flag"
        /// The variant was kept as a placeholder that never matches.
        case unrecognizedVariant = "unrecognized_variant"
        /// The variant had no integer `order` and was left out.
        case droppedVariant = "dropped_variant"
        /// The condition never matches, so whatever it guards never matches.
        case unrecognizedCondition = "unrecognized_condition"
        /// The test was left out; variants referencing it never match.
        case droppedTest = "dropped_test"
        /// The rollout was left out; variants referencing it never match.
        case droppedRollout = "dropped_rollout"
    }

    public let kind: Kind

    /// Where the entry sits in `config.json`, e.g. `flags["store/paywall"].production.variants[1]`.
    public let path: String

    /// Why the entry could not be used as published.
    public let reason: String

    public init(kind: Kind, path: String, reason: String) {
        self.kind = kind
        self.path = path
        self.reason = reason
    }

    public var description: String {
        "\(kind.rawValue) \(path): \(reason)"
    }
}

extension BuntingConfiguration {
    /// The outcome of decoding an accepted `config.json` artifact.
    public struct DecodeResult: Sendable {
        /// The configuration as this SDK evaluates it: skipped flags and dropped
        /// tests, rollouts and variants left out, unrecognized variants and
        /// conditions kept as placeholders that never match.
        public let configuration: BuntingConfiguration

        /// Everything the decoder could not use as published, in a stable order.
        public let issues: [ConfigDecodingIssue]

        /// `true` when decoding lost nothing: what was published is what the SDK uses.
        public var isLossless: Bool { issues.isEmpty }
    }

    /// Decodes `config.json` bytes by the v1 wire contract.
    ///
    /// Values decode by each flag's declared type, never by their JSON shape,
    /// and one bad entry never rejects the artifact (see ``ConfigDecodingIssue``).
    /// Each issue is also logged once per decode.
    ///
    /// - Parameter data: The exact artifact bytes.
    /// - Returns: The decoded configuration and every issue found.
    /// - Throws: ``ConfigArtifactRejection`` when the artifact is rejected outright.
    public static func decode(artifact data: Data) throws -> DecodeResult {
        let root: WireValue
        do {
            root = try JSONDecoder().decode(WireValue.self, from: data)
        } catch {
            throw ConfigArtifactRejection(reason: "not valid JSON")
        }
        return try ArtifactDecoder.decode(root)
    }
}

/// Applies the v1 wire contract to a raw artifact.
///
/// Mirrors the admin's reference decoder (`src/lib/artifact-decoder.ts`) rule
/// for rule; the conformance bundle's `decoding` set pins the behaviour.
struct ArtifactDecoder {
    static let supportedSchemaVersion: Double = 1

    private(set) var issues: [ConfigDecodingIssue] = []

    /// Decodes `root`, logs every issue once, and returns the result.
    static func decode(_ root: WireValue) throws -> BuntingConfiguration.DecodeResult {
        var decoder = ArtifactDecoder()
        let configuration = try decoder.configuration(from: root)
        for issue in decoder.issues {
            BuntingLog.config.error(
                "Config \(configuration.configVersion, privacy: .public): \(issue.kind.rawValue, privacy: .public) \(issue.path, privacy: .public): \(issue.reason, privacy: .public)"
            )
        }
        return BuntingConfiguration.DecodeResult(configuration: configuration, issues: decoder.issues)
    }

    // MARK: - Header

    mutating func configuration(from root: WireValue) throws -> BuntingConfiguration {
        guard case .object(let object) = root else {
            throw ConfigArtifactRejection(reason: "top level is not an object")
        }
        guard case .number(let schemaVersion)? = object["schema_version"],
            schemaVersion == Self.supportedSchemaVersion
        else {
            throw ConfigArtifactRejection(
                reason: "unsupported schema_version \(WireValue.stringify(object["schema_version"]))")
        }
        guard case .string(let configVersion)? = object["config_version"], configVersion.isEmpty == false
        else {
            throw ConfigArtifactRejection(reason: "missing config_version")
        }
        guard case .string(let publishedAtString)? = object["published_at"],
            let publishedAt = WireDate.parse(publishedAtString)
        else {
            throw ConfigArtifactRejection(reason: "published_at is not an ISO-8601 UTC instant")
        }
        guard case .string(let appIdentifier)? = object["app_identifier"] else {
            throw ConfigArtifactRejection(reason: "missing app_identifier")
        }
        guard case .object(let rawFlags)? = object["flags"] else {
            throw ConfigArtifactRejection(reason: "flags must be an object")
        }
        let rawTests = try optionalContainer("tests", in: object)
        let rawRollouts = try optionalContainer("rollouts", in: object)

        // Keys are visited in sorted order so issues come out in a stable order.
        var tests: [String: Test] = [:]
        for name in rawTests.keys.sorted() {
            if let raw = rawTests[name], let test = test(name: name, raw: raw) {
                tests[name] = test
            }
        }

        var rollouts: [String: Rollout] = [:]
        for name in rawRollouts.keys.sorted() {
            if let raw = rawRollouts[name], let rollout = rollout(name: name, raw: raw) {
                rollouts[name] = rollout
            }
        }

        var flags: [String: Flag] = [:]
        for key in rawFlags.keys.sorted() {
            if let raw = rawFlags[key], let flag = flag(key: key, raw: raw) {
                flags[key] = flag
            }
        }

        return BuntingConfiguration(
            schemaVersion: 1,
            configVersion: configVersion,
            publishedAt: publishedAt,
            appIdentifier: appIdentifier,
            flags: flags,
            tests: tests,
            rollouts: rollouts
        )
    }

    /// `tests` and `rollouts` may be absent or null; anything else must be an object.
    private func optionalContainer(_ name: String, in object: [String: WireValue]) throws
        -> [String: WireValue]
    {
        let value = object[name]
        if WireValue.isMissing(value) {
            return [:]
        }
        guard case .object(let container)? = value else {
            throw ConfigArtifactRejection(reason: "\(name) must be an object")
        }
        return container
    }

    private mutating func record(_ kind: ConfigDecodingIssue.Kind, _ path: String, _ reason: String) {
        issues.append(ConfigDecodingIssue(kind: kind, path: path, reason: reason))
    }

    // MARK: - Flags

    private mutating func flag(key: String, raw: WireValue) -> Flag? {
        let path = "flags[\"\(key)\"]"
        guard case .object(let object) = raw else {
            record(.skippedFlag, path, "not an object")
            return nil
        }
        guard case .string(let typeName)? = object["type"], let type = FlagType(rawValue: typeName) else {
            record(.skippedFlag, path, "unknown flag type \"\(WireValue.describe(object["type"]))\"")
            return nil
        }

        // Decode every environment into a scratch decoder first, so a flag that
        // is skipped reports only the skip, not the issues inside it.
        var scratch = ArtifactDecoder()
        var environments: [EnvironmentConfig] = []
        for name in ["development", "beta", "production"] {
            switch scratch.environment(object[name], type: type, path: "\(path).\(name)") {
            case .success(let config):
                environments.append(config)
            case .failure(let skip):
                record(.skippedFlag, path, skip.reason)
                return nil
            }
        }
        issues.append(contentsOf: scratch.issues)

        var description: String?
        if case .string(let text)? = object["description"] {
            description = text
        }
        return Flag(
            type: type,
            description: description,
            development: environments[0],
            beta: environments[1],
            production: environments[2],
            deprecated: object["deprecated"] == .bool(true)
        )
    }

    private struct FlagSkip: Error {
        let reason: String
    }

    private mutating func environment(_ raw: WireValue?, type: FlagType, path: String)
        -> Result<EnvironmentConfig, FlagSkip>
    {
        guard case .object(let object)? = raw else {
            return .failure(FlagSkip(reason: "\(path) is missing or not an object"))
        }
        guard let defaultValue = FlagValue(wire: object["default"], type: type) else {
            return .failure(FlagSkip(reason: "\(path).default is not a valid \(type.rawValue)"))
        }

        var rawVariants: [WireValue] = []
        let variantsValue = object["variants"]
        if WireValue.isMissing(variantsValue) == false {
            guard case .array(let elements)? = variantsValue else {
                return .failure(FlagSkip(reason: "\(path).variants must be an array"))
            }
            rawVariants = elements
        }

        var variants: [Variant] = []
        for (index, element) in rawVariants.enumerated() {
            if let variant = variant(element, type: type, path: "\(path).variants[\(index)]") {
                variants.append(variant)
            }
        }
        return .success(EnvironmentConfig(default: defaultValue, variants: variants))
    }

    // MARK: - Variants

    private mutating func variant(_ raw: WireValue, type: FlagType, path: String) -> Variant? {
        guard case .object(let object) = raw, let order = object["order"]?.safeInteger else {
            record(.droppedVariant, path, "missing integer order")
            return nil
        }

        switch object["type"] {
        case .string("conditional")?:
            guard let value = FlagValue(wire: object["value"], type: type) else {
                return placeholder(order: order, path, "value is not a valid \(type.rawValue)")
            }
            // Absent conditions match vacuously; keep them absent (nil) so the
            // decoded shape mirrors the wire.
            var conditions: [Condition]?
            if WireValue.isMissing(object["conditions"]) == false {
                guard let decoded = self.conditions(object["conditions"], path: path) else {
                    return placeholder(order: order, path, "conditions must be an array")
                }
                conditions = decoded
            }
            return Variant(
                type: .conditional, order: order, value: value, values: nil,
                conditions: conditions, test: nil, rollout: nil)

        case .string("test")?:
            guard case .string(let testName)? = object["test"] else {
                return placeholder(order: order, path, "missing test reference")
            }
            guard case .object(let rawValues)? = object["values"] else {
                return placeholder(order: order, path, "values must be an object")
            }
            var values: [String: FlagValue] = [:]
            for group in rawValues.keys.sorted() {
                guard let value = FlagValue(wire: rawValues[group], type: type) else {
                    return placeholder(
                        order: order, path, "group \"\(group)\" value is not a valid \(type.rawValue)")
                }
                values[group] = value
            }
            return Variant(
                type: .test, order: order, value: nil, values: values,
                conditions: nil, test: testName, rollout: nil)

        case .string("rollout")?:
            guard case .string(let rolloutName)? = object["rollout"] else {
                return placeholder(order: order, path, "missing rollout reference")
            }
            guard let value = FlagValue(wire: object["value"], type: type) else {
                return placeholder(order: order, path, "value is not a valid \(type.rawValue)")
            }
            return Variant(
                type: .rollout, order: order, value: value, values: nil,
                conditions: nil, test: nil, rollout: rolloutName)

        default:
            return placeholder(
                order: order, path, "unknown variant type \"\(WireValue.describe(object["type"]))\"")
        }
    }

    private mutating func placeholder(order: Int, _ path: String, _ reason: String) -> Variant {
        record(.unrecognizedVariant, path, reason)
        return Variant.unrecognized(order: order)
    }

    // MARK: - Conditions

    /// Absent or null conditions decode as empty; anything but an array is `nil`.
    private mutating func conditions(_ raw: WireValue?, path: String) -> [Condition]? {
        if WireValue.isMissing(raw) {
            return []
        }
        guard case .array(let elements)? = raw else {
            return nil
        }
        return elements.enumerated().map { index, element in
            condition(element, path: "\(path).conditions[\(index)]")
        }
    }

    private mutating func condition(_ raw: WireValue, path: String) -> Condition {
        guard case .object(let object) = raw else {
            return unrecognizedCondition(path, "not an object")
        }
        guard case .string(let typeName)? = object["type"], let type = ConditionType(wireName: typeName)
        else {
            return unrecognizedCondition(
                path, "unknown condition type \"\(WireValue.describe(object["type"]))\"")
        }
        guard case .string(let operatorName)? = object["operator"],
            let conditionOperator = ConditionOperator(wireName: operatorName)
        else {
            return unrecognizedCondition(
                path, "unknown operator \"\(WireValue.describe(object["operator"]))\"")
        }
        guard case .array(let rawValues)? = object["values"] else {
            return unrecognizedCondition(path, "values must be an array of strings")
        }
        var values: [String] = []
        for rawValue in rawValues {
            guard case .string(let value) = rawValue else {
                return unrecognizedCondition(path, "values must be an array of strings")
            }
            values.append(value)
        }
        return Condition(type: type, values: values, operator: conditionOperator)
    }

    private mutating func unrecognizedCondition(_ path: String, _ reason: String) -> Condition {
        record(.unrecognizedCondition, path, reason)
        return Condition.unrecognized
    }

    // MARK: - Tests and rollouts

    private mutating func test(name: String, raw: WireValue) -> Test? {
        let path = "tests[\"\(name)\"]"
        guard case .object(let object) = raw else {
            record(.droppedTest, path, "not an object")
            return nil
        }
        guard case .string(let salt)? = object["salt"] else {
            record(.droppedTest, path, "missing salt")
            return nil
        }
        let groups: [TestGroup]?
        switch Self.groups(object["groups"]) {
        case .success(let decoded):
            groups = decoded
        case .failure(let malformed):
            record(.droppedTest, path, malformed.reason)
            return nil
        }
        guard let conditions = self.conditions(object["conditions"], path: path) else {
            record(.droppedTest, path, "conditions must be an array")
            return nil
        }
        return Test(
            name: Self.string(object["name"]) ?? name,
            description: Self.string(object["description"]),
            type: "test",
            salt: salt,
            conditions: conditions,
            groups: groups
        )
    }

    private mutating func rollout(name: String, raw: WireValue) -> Rollout? {
        let path = "rollouts[\"\(name)\"]"
        guard case .object(let object) = raw else {
            record(.droppedRollout, path, "not an object")
            return nil
        }
        guard case .string(let salt)? = object["salt"] else {
            record(.droppedRollout, path, "missing salt")
            return nil
        }
        guard let percentage = Self.percentage(object["percentage"]) else {
            record(.droppedRollout, path, "percentage must be an integer from 0 to 100")
            return nil
        }
        guard let conditions = self.conditions(object["conditions"], path: path) else {
            record(.droppedRollout, path, "conditions must be an array")
            return nil
        }
        return Rollout(
            name: Self.string(object["name"]) ?? name,
            description: Self.string(object["description"]),
            type: "rollout",
            salt: salt,
            conditions: conditions,
            percentage: percentage
        )
    }

    private struct MalformedGroups: Error {
        let reason: String
    }

    /// Absent or null groups make a groupless test (whose variants never match);
    /// otherwise uniquely named groups with integer percentages summing to at most 100.
    private static func groups(_ raw: WireValue?) -> Result<[TestGroup]?, MalformedGroups> {
        if WireValue.isMissing(raw) {
            return .success(nil)
        }
        guard case .array(let elements)? = raw else {
            return .failure(MalformedGroups(reason: "groups must be an array"))
        }
        var groups: [TestGroup] = []
        var names = Set<String>()
        var total = 0
        for element in elements {
            guard case .object(let object) = element,
                case .string(let name)? = object["name"],
                name.isEmpty == false
            else {
                return .failure(MalformedGroups(reason: "every group needs a name"))
            }
            guard let percentage = percentage(object["percentage"]) else {
                return .failure(
                    MalformedGroups(reason: "group \"\(name)\" percentage must be an integer from 0 to 100"))
            }
            guard names.insert(name).inserted else {
                return .failure(MalformedGroups(reason: "duplicate group \"\(name)\""))
            }
            total += percentage
            groups.append(TestGroup(name: name, percentage: percentage))
        }
        if total > 100 {
            return .failure(MalformedGroups(reason: "group percentages sum to \(total), more than 100"))
        }
        return .success(groups)
    }

    private static func percentage(_ raw: WireValue?) -> Int? {
        guard let value = raw?.safeInteger, value >= 0, value <= 100 else { return nil }
        return value
    }

    private static func string(_ raw: WireValue?) -> String? {
        if case .string(let value)? = raw {
            return value
        }
        return nil
    }
}

// MARK: - Typed values (C2)

extension FlagValue {
    /// Decodes a wire value by the flag's declared type, never by its JSON shape.
    ///
    /// - bool: a JSON boolean
    /// - int: a JSON number with no fractional part (`2.0` is the int `2`)
    /// - double: any finite JSON number (`3` is the double `3.0`)
    /// - string: any JSON string, verbatim
    /// - date: a string holding an ISO-8601 UTC instant, with or without fractional seconds
    /// - json: a string holding JSON text, verbatim (never a raw object or array)
    ///
    /// Returns `nil` when the value isn't valid for `type`.
    init?(wire: WireValue?, type: FlagType) {
        switch (type, wire) {
        case (.boolean, .bool(let value)?):
            self = .boolean(value)
        case (.integer, let number?):
            guard let value = number.safeInteger else { return nil }
            self = .integer(value)
        case (.double, .number(let value)?):
            guard value.isFinite else { return nil }
            self = .double(value)
        case (.string, .string(let value)?):
            self = .string(value)
        case (.date, .string(let value)?):
            guard let date = WireDate.parse(value) else { return nil }
            self = .date(date)
        case (.json, .string(let value)?):
            self = .json(value)
        default:
            return nil
        }
    }
}
