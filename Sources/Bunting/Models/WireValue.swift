import Foundation

/// A raw JSON value from `config.json`, decoded without interpretation.
///
/// The artifact decoder reads the whole document into this shape first and then
/// applies the v1 wire contract entry by entry, so one malformed entry never
/// fails the container it sits in. Numbers are held as `Double`, exactly as the
/// admin's JavaScript reference decoder sees them.
enum WireValue: Decodable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([WireValue])
    case object([String: WireValue])
    /// A value Foundation cannot represent, such as a number outside the
    /// `Double` range. It is never valid anywhere in the contract.
    case unrepresentable

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode([String: WireValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([WireValue].self) {
            self = .array(value)
        } else {
            self = .unrepresentable
        }
    }

    /// The largest integer a JavaScript number holds exactly (`Number.MAX_SAFE_INTEGER`).
    static let maxSafeInteger: Double = 9_007_199_254_740_991

    /// The value as an integer when it is a whole JSON number in the safe
    /// integer range (`Number.isSafeInteger` in the reference). `2.0` is `2`.
    var safeInteger: Int? {
        guard case .number(let number) = self,
            number.isFinite,
            number.rounded(.towardZero) == number,
            abs(number) <= Self.maxSafeInteger
        else {
            return nil
        }
        return Int(number)
    }

    /// Whether `value` is absent or JSON `null`; the contract treats both alike.
    static func isMissing(_ value: WireValue?) -> Bool {
        value == nil || value == .null
    }

    /// Renders a value for a decode-issue reason, the way the reference's
    /// `String(value)` would.
    static func describe(_ value: WireValue?) -> String {
        guard let value else { return "undefined" }
        switch value {
        case .null:
            return "null"
        case .bool(let bool):
            return bool ? "true" : "false"
        case .number(let number):
            // JavaScript prints whole numbers below 1e21 without a fraction.
            if number.rounded(.towardZero) == number, abs(number) < 1e21 {
                return number == 0 ? "0" : String(format: "%.0f", number)
            }
            return String(number)
        case .string(let string):
            return string
        case .array(let elements):
            return elements.map { element in
                element == .null ? "" : describe(element)
            }.joined(separator: ",")
        case .object:
            return "[object Object]"
        case .unrepresentable:
            return "Infinity"
        }
    }

    /// Renders a scalar the way the reference's `JSON.stringify(value)` would
    /// (strings quoted), for the `schema_version` rejection reason.
    static func stringify(_ value: WireValue?) -> String {
        if case .string(let string)? = value {
            return "\"\(string)\""
        }
        return describe(value)
    }
}

/// ISO-8601 UTC instants as the v1 contract defines them: `YYYY-MM-DDTHH:MM:SSZ`
/// on a real calendar date (year 0001 or later), with 0 to 3 fraction digits (what
/// the admin's `Date#toISOString` emits). Date-only strings, offsets, `24:00`, leap
/// seconds and finer precision are invalid, so every SDK reads every valid value the
/// same way. Fields are checked one by one rather than trusting a lenient parser.
enum WireDate {
    /// Parses a contract instant, or returns `nil` when the string isn't one.
    static func parse(_ string: String) -> Date? {
        let bytes = Array(string.utf8)
        // 20 bytes without a fraction; `.` plus 1 to 3 digits adds 2 to 4.
        guard bytes.count == 20 || (22...24).contains(bytes.count),
            bytes.last == UInt8(ascii: "Z"),
            bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
            bytes[10] == UInt8(ascii: "T"),
            bytes[13] == UInt8(ascii: ":"), bytes[16] == UInt8(ascii: ":"),
            let year = number(bytes, 0..<4),
            let month = number(bytes, 5..<7),
            let day = number(bytes, 8..<10),
            let hour = number(bytes, 11..<13),
            let minute = number(bytes, 14..<16),
            let second = number(bytes, 17..<19)
        else {
            return nil
        }

        var fraction = 0.0
        if bytes.count > 20 {
            let digits = 20..<(bytes.count - 1)
            guard bytes[19] == UInt8(ascii: "."), let value = number(bytes, digits) else { return nil }
            fraction = Double(value) / pow(10, Double(digits.count))
        }

        // Year 0000 is excluded: calendars disagree on it (proleptic Gregorian has
        // a year 0, Foundation's Gregorian calendar does not).
        guard year >= 1,
            (1...12).contains(month),
            day >= 1, day <= daysInMonth(year: year, month: month),
            hour <= 23, minute <= 59, second <= 59
        else {
            return nil
        }

        let seconds = daysSinceEpoch(year: year, month: month, day: day) * 86_400
            + hour * 3_600 + minute * 60 + second
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    /// The ASCII digits in `range` as a number, or `nil` if any byte isn't `0`-`9`.
    private static func number(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
        var value = 0
        for index in range {
            let byte = bytes[index]
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
            value = value * 10 + Int(byte - UInt8(ascii: "0"))
        }
        return value
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return isLeap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }

    /// Days from 1970-01-01 to a proleptic Gregorian date (Hinnant's `days_from_civil`).
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
