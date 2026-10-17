import Foundation

@testable import Bunting

/// Builds `config.json` artifacts as raw JSON text, so decoding tests exercise the
/// real wire path (bytes → ``BuntingConfiguration/decode(artifact:)``) rather than
/// constructing models in memory.
enum ArtifactJSON {
    /// A complete artifact around the given `flags`, `tests` and `rollouts` JSON object bodies.
    static func make(
        flags: String = "{}",
        tests: String? = "{}",
        rollouts: String? = "{}",
        header: String = """
            "schema_version": 1, "config_version": "2026-10-17.1",
            "published_at": "2026-10-17T00:00:00Z", "app_identifier": "test-app"
            """
    ) -> Data {
        var members = [header, "\"flags\": \(flags)"]
        if let tests { members.append("\"tests\": \(tests)") }
        if let rollouts { members.append("\"rollouts\": \(rollouts)") }
        return Data("{ \(members.joined(separator: ", ")) }".utf8)
    }

    /// A flag whose three environments all share `environment` (a JSON object body).
    static func flag(type: String, environment: String) -> String {
        """
        { "type": "\(type)", "development": \(environment), "beta": \(environment), "production": \(environment) }
        """
    }

    /// A flag of `type` whose every environment has `default` and `variants` (JSON texts).
    static func flag(type: String, default defaultValue: String, variants: String = "[]") -> String {
        flag(type: type, environment: "{ \"default\": \(defaultValue), \"variants\": \(variants) }")
    }

    /// Decodes an artifact holding a single flag `key` and returns the decode result.
    static func decode(key: String = "f", flag: String, tests: String = "{}", rollouts: String = "{}")
        throws -> BuntingConfiguration.DecodeResult
    {
        try BuntingConfiguration.decode(
            artifact: make(flags: "{ \"\(key)\": \(flag) }", tests: tests, rollouts: rollouts))
    }

    /// The decoded production default of a single `type` flag whose default is `value`,
    /// or `nil` when the decoder skipped the flag.
    static func decodedDefault(type: String, value: String) throws -> FlagValue? {
        try decode(flag: flag(type: type, default: value)).configuration.flags["f"]?.production.default
    }
}
