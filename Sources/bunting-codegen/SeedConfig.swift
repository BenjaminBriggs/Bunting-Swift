import Foundation

// MARK: - Wire Model

/// The seed config as codegen reads it. Only `flags` matters; everything else in
/// the artifact (tests, rollouts, metadata) is irrelevant to accessor generation.
struct SeedConfig: Decodable {
    let flags: [String: SeedFlag]
}

/// One flag entry, decoded leniently so a single malformed flag is skipped with a
/// warning instead of sending the whole seed to fallback mode. Decoding never
/// throws; ``validate(key:)`` decides whether the entry can generate accessors.
struct SeedFlag: Decodable {
    var isObject = true
    var type: String?
    var description: String?
    var deprecated = false
    var hasDevelopment = false
    var developmentDefault: RawJSONValue?
    var usesUnsupportedDefaultKey = false

    private enum CodingKeys: String, CodingKey {
        case type, description, deprecated, development
    }

    private enum EnvironmentKeys: String, CodingKey {
        case `default`
        // Legacy spellings that are no longer part of the contract. Only read to
        // give a better warning when a seed still uses them.
        case defaultValue, defaultdefault
    }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            isObject = false
            return
        }
        type = try? container.decode(String.self, forKey: .type)
        description = try? container.decode(String.self, forKey: .description)
        deprecated = (try? container.decode(Bool.self, forKey: .deprecated)) ?? false

        guard
            let development = try? container.nestedContainer(
                keyedBy: EnvironmentKeys.self, forKey: .development)
        else { return }
        hasDevelopment = true
        developmentDefault = try? development.decodeIfPresent(RawJSONValue.self, forKey: .default)
        usesUnsupportedDefaultKey =
            development.contains(.defaultValue) || development.contains(.defaultdefault)
    }
}

/// A JSON value captured in every primitive shape it decodes as, so it can be
/// checked against the flag's declared type rather than guessed from its shape.
struct RawJSONValue: Decodable {
    let bool: Bool?
    let int: Int?
    let double: Double?
    let string: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        bool = try? container.decode(Bool.self)
        int = try? container.decode(Int.self)
        double = try? container.decode(Double.self)
        string = try? container.decode(String.self)
    }
}

// MARK: - Validated Model

/// Wire flag types. Raw values match `FlagType` in the Bunting library.
enum SeedFlagType: String, CaseIterable {
    case bool, string, int, double, date, json

    var swiftType: String {
        switch self {
        case .bool: return "Bool"
        case .string: return "String"
        case .int: return "Int"
        case .double: return "Double"
        case .date: return "Date"
        case .json: return "JSONData?"
        }
    }

    /// How a default of this type is spelled in JSON, for skip warnings.
    var expectedValue: String {
        switch self {
        case .bool: return "a JSON boolean"
        case .string: return "a JSON string"
        case .int: return "a JSON number with no fractional part, between -9007199254740991 and 9007199254740991"
        case .double: return "a finite JSON number"
        case .date: return "an ISO-8601 UTC date-time string such as 2026-01-01T00:00:00Z"
        case .json: return "a JSON-encoded string"
        }
    }
}

/// A development default coerced to the flag's declared type.
enum TypedDefault {
    case bool(Bool)
    case string(String)
    case int(Int)
    case double(Double)
    case date(Date)
    /// The JSON-encoded string, kept verbatim.
    case json(String)
}

/// A flag that passed validation and will get generated accessors.
struct FlagSpec {
    let key: String
    let type: SeedFlagType
    let description: String?
    let deprecated: Bool
    let defaultValue: TypedDefault
}

extension SeedFlag {
    /// Checks the entry against the v1 typed-value contract: the declared `type`
    /// must be known and the development `default` must be a value of that type.
    /// Returns the spec to generate, or the reason the flag is skipped.
    func validate(key: String) -> Result<FlagSpec, SkipReason> {
        guard isObject else { return .failure(SkipReason("is not a JSON object")) }
        guard let rawType = type else { return .failure(SkipReason("has no \"type\"")) }
        guard let flagType = SeedFlagType(rawValue: rawType) else {
            let known = SeedFlagType.allCases.map(\.rawValue).joined(separator: ", ")
            return .failure(
                SkipReason("has unknown type \(String(reflecting: rawType)) (expected one of: \(known))"))
        }
        guard hasDevelopment else {
            return .failure(SkipReason("has no \"development\" environment"))
        }
        guard let raw = developmentDefault else {
            if usesUnsupportedDefaultKey {
                return .failure(
                    SkipReason(
                        "has no development \"default\" (the legacy \"defaultValue\" and \"defaultdefault\" keys are not supported; rename the key to \"default\")"
                    ))
            }
            return .failure(SkipReason("has no development \"default\""))
        }
        guard let value = Self.coerce(raw, to: flagType) else {
            return .failure(
                SkipReason(
                    "has a development default that does not match type \"\(flagType.rawValue)\" (expected \(flagType.expectedValue))"
                ))
        }
        return .success(
            FlagSpec(
                key: key, type: flagType, description: description, deprecated: deprecated,
                defaultValue: value))
    }

    /// Interprets `raw` strictly by `type`, never by shape, using the same rules
    /// as the admin's reference decoder (`isValidWireValue` in
    /// bunting-admin/src/lib/artifact-decoder.ts):
    /// - bool: a JSON boolean
    /// - int: a JSON number with no fractional part (`2.0` and `1e3` count) in
    ///   the safe-integer range, so every SDK and the admin agree on its value
    /// - double: any finite JSON number
    /// - string, json: a JSON string, kept verbatim
    /// - date: an ISO-8601 UTC instant (see ``parseISOInstant(_:)``)
    static func coerce(_ raw: RawJSONValue, to type: SeedFlagType) -> TypedDefault? {
        switch type {
        case .bool:
            return raw.bool.map(TypedDefault.bool)
        case .int:
            guard raw.bool == nil, let value = raw.int, safeIntegerRange.contains(value) else {
                return nil
            }
            return .int(value)
        case .double:
            // JSONDecoder rejects numbers that overflow Double, so this is finite.
            guard raw.bool == nil else { return nil }
            return raw.double.map(TypedDefault.double)
        case .string:
            return raw.string.map(TypedDefault.string)
        case .json:
            return raw.string.map(TypedDefault.json)
        case .date:
            return raw.string.flatMap(parseISOInstant).map(TypedDefault.date)
        }
    }

    /// JavaScript's `Number.MIN_SAFE_INTEGER...Number.MAX_SAFE_INTEGER`.
    static let safeIntegerRange = -9_007_199_254_740_991...9_007_199_254_740_991

    /// Parses `YYYY-MM-DDTHH:MM:SSZ` with up to three fractional-second digits,
    /// naming a real calendar date and time (year 0001-9999, month 1-12, day
    /// within the month counting leap years, hour 0-23, minute and second 0-59).
    /// UTC offsets,
    /// date-only strings, year 0000, `24:00`, leap seconds and finer fractions
    /// are not valid wire dates. The fields are checked here rather than by
    /// ISO8601DateFormatter, which accepts `24:00` and rolls Feb 30 into March.
    static func parseISOInstant(_ string: String) -> Date? {
        let pattern =
            /([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]{1,3})?Z/
        guard let match = string.wholeMatch(of: pattern),
            let year = Int(match.output.1), let month = Int(match.output.2),
            let day = Int(match.output.3), let hour = Int(match.output.4),
            let minute = Int(match.output.5), let second = Int(match.output.6),
            year >= 1, (1...12).contains(month), day >= 1,
            day <= daysInMonth(month, year: year),
            hour <= 23, minute <= 59, second <= 59
        else { return nil }

        let fraction = match.output.7.flatMap { Double("0" + $0) } ?? 0
        let wholeSeconds =
            daysSinceEpoch(year: year, month: month, day: day) * 86_400
            + hour * 3_600 + minute * 60 + second
        return Date(timeIntervalSince1970: Double(wholeSeconds) + fraction)
    }

    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 2:
            let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            return isLeap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Days from 1970-01-01 in the proleptic Gregorian calendar (the calendar
    /// JavaScript's Date uses), via Howard Hinnant's days_from_civil.
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}

/// Why a flag was skipped. Reported as a warning, never a build failure.
struct SkipReason: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
