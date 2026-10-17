import Foundation
import Testing

@testable import Bunting

/// Covers artifact decoding/evaluation mismatches found in the cross-repo
/// audit between the admin's published `config.json` and this SDK's decoders.
/// Values decode by the flag's declared type (C2), never by their JSON shape.
@Suite("Decoding Alignment")
struct DecodingAlignmentTests {

    // MARK: - Date flag values with and without fractional seconds

    @Test("Date flag value with fractional seconds decodes as .date")
    func dateFlagValueWithFractionalSeconds() throws {
        let value = try ArtifactJSON.decodedDefault(type: "date", value: "\"2026-07-01T10:00:04.796Z\"")
        let date = try #require(value?.dateValue)
        #expect(abs(date.timeIntervalSince1970 - 1_782_900_004.796) < 0.0005)
    }

    @Test("Date flag value without fractional seconds decodes as .date")
    func dateFlagValueWithoutFractionalSeconds() throws {
        let value = try ArtifactJSON.decodedDefault(type: "date", value: "\"2026-07-01T10:00:04Z\"")
        #expect(value == .date(Date(timeIntervalSince1970: 1_782_900_004)))
    }

    // MARK: - Numbers decode by declared type

    @Test("A whole-number double flag value decodes as .double")
    func wholeNumberDoubleDecodesAsDouble() throws {
        // `2` on the wire in a double flag is the double 2.0, not an integer the
        // accessor has to coerce.
        let value = try ArtifactJSON.decodedDefault(type: "double", value: "2")
        #expect(value == .double(2))
        #expect(value?.doubleValue == 2.0)
    }

    @Test("An int flag value written as 2.0 decodes as the integer 2")
    func intWrittenAsFloatDecodesAsInteger() throws {
        let value = try ArtifactJSON.decodedDefault(type: "int", value: "2.0")
        #expect(value == .integer(2))
        #expect(value?.intValue == 2)
    }

    @Test("Fractional double flag value is unaffected")
    func fractionalDoubleValueUnaffected() throws {
        let value = try ArtifactJSON.decodedDefault(type: "double", value: "2.5")
        #expect(value == .double(2.5))
    }

    // MARK: - schema_version validation

    private func configJSON(schemaVersion: String) -> Data {
        ArtifactJSON.make(
            header: """
                "schema_version": \(schemaVersion), "config_version": "2026-07-01.1",
                "published_at": "2026-07-01T00:00:00Z", "app_identifier": "test-app"
                """)
    }

    @Test("schema_version 1 decodes successfully")
    func schemaVersionOneSucceeds() throws {
        let config = try JSONDecoder().decode(BuntingConfiguration.self, from: configJSON(schemaVersion: "1"))
        #expect(config.schemaVersion == 1)
    }

    @Test(
        "Any schema_version other than 1 rejects the artifact",
        arguments: [
            ("2", "unsupported schema_version 2"),
            ("\"1\"", "unsupported schema_version \"1\""),
            ("null", "unsupported schema_version null"),
        ])
    func otherSchemaVersionsReject(schemaVersion: String, reason: String) {
        #expect(throws: ConfigArtifactRejection(reason: reason)) {
            try BuntingConfiguration.decode(artifact: configJSON(schemaVersion: schemaVersion))
        }
        #expect(throws: ConfigArtifactRejection(reason: reason)) {
            try JSONDecoder().decode(BuntingConfiguration.self, from: configJSON(schemaVersion: schemaVersion))
        }
    }
}
