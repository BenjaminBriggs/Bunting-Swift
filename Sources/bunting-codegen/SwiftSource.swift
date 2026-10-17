import Foundation

/// Helpers for turning seed data (flag keys, descriptions, defaults) into Swift
/// source that always compiles and means exactly what the seed says.
enum SwiftSource {

    // MARK: Identifiers

    /// Reserved words that must be backticked to be used as a property name.
    /// Generated identifiers always start with a lowercase letter or `_`, so the
    /// capitalized keywords (`Any`, `Self`, `Type`, `Protocol`) can't occur.
    static let reservedWords: Set<String> = [
        // Declarations
        "associatedtype", "borrowing", "class", "consuming", "deinit", "enum", "extension",
        "fileprivate", "func", "import", "init", "inout", "internal", "let", "nonisolated",
        "open", "operator", "private", "precedencegroup", "protocol", "public", "rethrows",
        "static", "struct", "subscript", "typealias", "var",
        // Statements
        "break", "case", "catch", "continue", "default", "defer", "do", "else", "fallthrough",
        "for", "guard", "if", "in", "repeat", "return", "switch", "throw", "where", "while",
        // Expressions and types
        "as", "await", "false", "is", "nil", "self", "super", "throws", "true", "try",
    ]

    /// Splits a key segment into ASCII alphanumeric words; every other character
    /// (`_`, `-`, `.`, `/`, non-ASCII) is a separator.
    private static func words(_ raw: String) -> [String] {
        raw.split(whereSeparator: { ($0.isASCII && ($0.isLetter || $0.isNumber)) == false })
            .map(String.init)
    }

    /// `use_new_paywall_design` -> `useNewPaywallDesign`. Returns nil when the
    /// input has no ASCII letters or digits to build a name from. The result is
    /// unescaped; pass it through ``escaped(_:)`` before emitting it.
    static func lowerCamelIdentifier(_ raw: String) -> String? {
        let parts = words(raw)
        guard let first = parts.first else { return nil }
        let head = first.prefix(1).lowercased() + first.dropFirst()
        return prefixedIfNeeded(head + parts.dropFirst().map(\.capitalized).joined())
    }

    /// `user_profile` -> `UserProfile`. Same rules as ``lowerCamelIdentifier(_:)``.
    static func upperCamelIdentifier(_ raw: String) -> String? {
        let parts = words(raw)
        guard let first = parts.first else { return nil }
        let head = first.prefix(1).uppercased() + first.dropFirst()
        return prefixedIfNeeded(head + parts.dropFirst().map(\.capitalized).joined())
    }

    /// Identifiers can't start with a digit: `3d_touch` -> `_3dTouch`.
    private static func prefixedIfNeeded(_ identifier: String) -> String {
        guard let first = identifier.first, first.isNumber else { return identifier }
        return "_" + identifier
    }

    /// Backticks reserved words so they can be used as property names.
    static func escaped(_ identifier: String) -> String {
        reservedWords.contains(identifier) ? "`\(identifier)`" : identifier
    }

    // MARK: Literals

    /// A double-quoted Swift string literal whose value is exactly `value`.
    /// Backslashes are escaped first, which also neutralizes `\(` interpolation.
    static func stringLiteral(_ value: String) -> String {
        var literal = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": literal += "\\\\"
            case "\"": literal += "\\\""
            case "\n": literal += "\\n"
            case "\r": literal += "\\r"
            case "\t": literal += "\\t"
            case "\0": literal += "\\0"
            default:
                if isInvisible(scalar) {
                    literal += "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
                } else {
                    literal.unicodeScalars.append(scalar)
                }
            }
        }
        return literal + "\""
    }

    /// Shortest round-tripping Double literal (`2.0`, `0.1`, `1e-07`).
    static func doubleLiteral(_ value: Double) -> String {
        "\(value)"
    }

    // MARK: Comments

    /// Splits text into lines that are safe to put after `///`: every Unicode
    /// line break starts a new line and control or bidi formatting characters
    /// are replaced with spaces.
    static func commentLines(_ text: String) -> [String] {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines).map(commentSafe)
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// Single-line comment-safe form of `text` (line breaks become spaces).
    static func commentSafe(_ text: String) -> String {
        var line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let isLineBreak = CharacterSet.newlines.contains(scalar)
            line.append(isLineBreak || isInvisible(scalar) ? " " : scalar)
        }
        return String(line).trimmingCharacters(in: .whitespaces)
    }

    /// Control, formatting (including bidi overrides), separator, and
    /// unassigned scalars. These are escaped in literals and blanked in comments
    /// so generated source never hides or reorders text.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate,
            .unassigned:
            return true
        default:
            return false
        }
    }
}
