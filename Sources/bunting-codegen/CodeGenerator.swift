import Foundation

// MARK: - Plan

/// A validated flag and the (unescaped) Swift name its accessors get.
struct PlannedFlag {
    let spec: FlagSpec
    let identifier: String
}

/// Flags sharing the first `/` segment of their key.
struct PlannedNamespace {
    let segment: String
    let propertyIdentifier: String
    let typeIdentifier: String
    let flags: [PlannedFlag]
}

/// What will be generated, plus everything worth telling the developer about.
/// Skips are warnings; collisions are the one condition that fails the build.
struct GenerationPlan {
    var rootFlags: [PlannedFlag] = []
    var namespaces: [PlannedNamespace] = []
    var skipped: [(key: String, reason: String)] = []
    var collisions: [String] = []

    /// Public properties of `Bunting`. A generated accessor with the same name
    /// in the app's module would shadow them (`Bunting.shared` stops resolving,
    /// for instance), so these names are treated as collisions. Methods don't
    /// conflict with a property of the same base name and aren't listed. Keep in
    /// sync with Sources/Bunting/Bunting.swift (CodegenTests checks this).
    static let buntingProperties: [String] = [
        "cachedLocalID", "configSource", "configVersion", "configuration", "environment",
        "etag", "eventsDelegate", "lastFetchTime", "localID", "publishedAt", "shared",
        "signatureVerified", "userFingerprint",
    ]

    /// Members of `BuntingPaths` besides generated descriptors.
    static let buntingPathsMembers: [String] = ["allFlags", "bunting"]

    init(config: SeedConfig) {
        var root: [PlannedFlag] = []
        var grouped: [String: [PlannedFlag]] = [:]

        for key in config.flags.keys.sorted() {
            guard let flag = config.flags[key] else { continue }
            let spec: FlagSpec
            switch flag.validate(key: key) {
            case .success(let validated):
                spec = validated
            case .failure(let reason):
                skipped.append((key, reason.message))
                continue
            }

            // `a/b/c` lives in namespace `a` as `bC`; deeper segments are flattened.
            let segments = key.split(separator: "/").map(String.init)
            if segments.count <= 1 {
                guard let identifier = SwiftSource.lowerCamelIdentifier(key) else {
                    skipped.append((key, Self.noIdentifierReason))
                    continue
                }
                root.append(PlannedFlag(spec: spec, identifier: identifier))
            } else {
                let name = segments.dropFirst().joined(separator: "_")
                guard SwiftSource.lowerCamelIdentifier(segments[0]) != nil,
                    let identifier = SwiftSource.lowerCamelIdentifier(name)
                else {
                    skipped.append((key, Self.noIdentifierReason))
                    continue
                }
                grouped[segments[0], default: []].append(
                    PlannedFlag(spec: spec, identifier: identifier))
            }
        }

        rootFlags = root
        namespaces = grouped.keys.sorted().compactMap { segment in
            guard let flags = grouped[segment],
                let property = SwiftSource.lowerCamelIdentifier(segment),
                let type = SwiftSource.upperCamelIdentifier(segment)
            else { return nil }
            return PlannedNamespace(
                segment: segment, propertyIdentifier: property,
                typeIdentifier: type + "Namespace", flags: flags)
        }
        collisions = findCollisions()
    }

    private static let noIdentifierReason =
        "has no ASCII letters or digits to build a Swift identifier from"

    /// Every scope that receives generated declarations must not declare the same
    /// identifier twice. Distinct keys can map to one identifier (`a/b_c` and
    /// `a/b/c` both become `bC`), and silently dropping one would be worse than
    /// failing, so each clash is reported naming both keys.
    private func findCollisions() -> [String] {
        var messages: [String] = []

        // Top level: members of `extension Bunting` and `extension BuntingPaths`.
        var reserved: [String: String] = [:]
        for name in Self.buntingProperties { reserved[name] = "a property of Bunting" }
        for name in Self.buntingPathsMembers { reserved[name] = "a member of BuntingPaths" }
        var topLevel = Scope(name: "at the top level", reserved: reserved)
        for flag in rootFlags {
            topLevel.claim(flag.identifier, by: "flag key \(Self.quoted(flag.spec.key))")
        }
        for namespace in namespaces {
            let owner =
                "namespace \(Self.quoted(namespace.segment)) (from flag key \(Self.quoted(namespace.flags[0].spec.key)))"
            if topLevel.claim(namespace.propertyIdentifier, by: owner) {
                topLevel.claim(namespace.typeIdentifier, by: owner)
            }
        }
        messages += topLevel.collisions

        // Inside each namespace struct.
        for namespace in namespaces {
            var scope = Scope(name: "in namespace \(Self.quoted(namespace.segment))", reserved: [:])
            for flag in namespace.flags {
                scope.claim(flag.identifier, by: "flag key \(Self.quoted(flag.spec.key))")
            }
            messages += scope.collisions
        }
        return messages
    }

    static func quoted(_ key: String) -> String {
        String(reflecting: key)
    }

    private struct Scope {
        let name: String
        let reserved: [String: String]
        var claimed: [String: String] = [:]
        var collisions: [String] = []

        /// Records `identifier` for `owner`; returns false if it was already taken.
        @discardableResult
        mutating func claim(_ identifier: String, by owner: String) -> Bool {
            if let existing = reserved[identifier] {
                collisions.append(
                    "\(owner) generates the Swift identifier '\(identifier)' \(name), which is already \(existing). Rename the flag."
                )
                return false
            }
            if let existing = claimed[identifier] {
                collisions.append(
                    "\(existing) and \(owner) both generate the Swift identifier '\(identifier)' \(name). Rename one of the flags."
                )
                return false
            }
            claimed[identifier] = owner
            return true
        }
    }
}

// MARK: - Code Generation

struct CodeGenerator {
    let plan: GenerationPlan

    func generate() -> String {
        var out = SourceWriter()
        out.line("// Generated by Bunting Codegen")
        out.line("// DO NOT EDIT - This file is automatically generated")
        out.line("//")
        out.line("// To regenerate:")
        out.line("// 1. Update your BuntingConfig.json")
        out.line("// 2. Rebuild your project")
        if plan.skipped.isEmpty == false {
            out.line("//")
            out.line("// Skipped flags (no typed accessors generated):")
            for skip in plan.skipped {
                out.line("// - \(SwiftSource.commentSafe(GenerationPlan.quoted(skip.key))) \(SwiftSource.commentSafe(skip.reason))")
            }
        }
        out.line()
        out.line("import Foundation")
        out.line("import Bunting")
        out.line()
        out.line("// MARK: - Generated Flag Accessors")
        out.line()
        out.line("extension Bunting {")
        out.indent()
        for flag in plan.rootFlags {
            out.line()
            writeAccessor(flag, receiver: "self", to: &out)
        }
        for namespace in plan.namespaces {
            out.line()
            writeAccessorNamespace(namespace, to: &out)
        }
        out.outdent()
        out.line("}")
        out.line()
        out.line("// MARK: - Generated Flag Descriptors")
        out.line()
        out.line("extension BuntingPaths {")
        out.indent()
        for flag in plan.rootFlags {
            out.line()
            writeDescriptor(flag, to: &out)
        }
        for namespace in plan.namespaces {
            out.line()
            writeDescriptorNamespace(namespace, to: &out)
        }
        out.line()
        writeAllFlags(to: &out)
        out.outdent()
        out.line("}")
        return out.text
    }

    // MARK: Bunting accessors

    private func writeAccessorNamespace(_ namespace: PlannedNamespace, to out: inout SourceWriter) {
        let type = SwiftSource.escaped(namespace.typeIdentifier)
        out.line("/// Namespace for '\(SwiftSource.commentSafe(namespace.segment))' flags")
        out.line("var \(SwiftSource.escaped(namespace.propertyIdentifier)): \(type) {")
        out.line("    \(type)(self)")
        out.line("}")
        out.line()
        // Nested types don't inherit Bunting's main-actor isolation, and the flag
        // accessors they call are main-actor isolated.
        out.line("@MainActor")
        out.line("struct \(type) {")
        out.indent()
        out.line("private let _bunting: Bunting")
        out.line()
        out.line("init(_ bunting: Bunting) {")
        out.line("    self._bunting = bunting")
        out.line("}")
        for flag in namespace.flags {
            out.line()
            writeAccessor(flag, receiver: "_bunting", to: &out)
        }
        out.outdent()
        out.line("}")
    }

    private func writeAccessor(_ flag: PlannedFlag, receiver: String, to out: inout SourceWriter) {
        let spec = flag.spec
        writeDocComment(for: spec, includeType: true, to: &out)
        // Archived flags carry a deprecation marker. Surface it to consumers as a
        // compiler warning so they clean up call sites before the flag is deleted.
        if spec.deprecated {
            out.line("@available(*, deprecated, message: \"Flag archived\")")
        }
        out.line("var \(SwiftSource.escaped(flag.identifier)): \(spec.type.swiftType) {")
        out.line("    \(readExpression(spec, receiver: receiver))")
        out.line("}")
    }

    // MARK: BuntingPaths descriptors

    private func writeDescriptorNamespace(_ namespace: PlannedNamespace, to out: inout SourceWriter) {
        let type = SwiftSource.escaped(namespace.typeIdentifier)
        out.line("/// Descriptor namespace for '\(SwiftSource.commentSafe(namespace.segment))' flags")
        out.line("var \(SwiftSource.escaped(namespace.propertyIdentifier)): \(type) {")
        out.line("    \(type)()")
        out.line("}")
        out.line()
        out.line("struct \(type) {")
        out.indent()
        for (index, flag) in namespace.flags.enumerated() {
            if index > 0 { out.line() }
            writeDescriptor(flag, to: &out)
        }
        out.outdent()
        out.line("}")
    }

    private func writeDescriptor(_ flag: PlannedFlag, to out: inout SourceWriter) {
        let spec = flag.spec
        writeDocComment(for: spec, includeType: false, to: &out)
        out.line("var \(SwiftSource.escaped(flag.identifier)): FlagDescriptor<\(spec.type.swiftType)> {")
        out.line(
            "    FlagDescriptor(key: \(SwiftSource.stringLiteral(spec.key)), defaultValue: \(descriptorDefault(spec))) { bunting in"
        )
        out.line("        \(readExpression(spec, receiver: "bunting"))")
        out.line("    }")
        out.line("}")
    }

    private func writeAllFlags(to out: inout SourceWriter) {
        let all = (plan.rootFlags + plan.namespaces.flatMap(\.flags)).sorted {
            $0.spec.key < $1.spec.key
        }
        out.line("/// Every generated flag, for rendering current values in debug UI.")
        out.line("var allFlags: [FlagListItem] {")
        out.indent()
        if all.isEmpty {
            out.line("[]")
        } else {
            out.line("[")
            for flag in all {
                let spec = flag.spec
                out.line(
                    "    FlagListItem(key: \(SwiftSource.stringLiteral(spec.key)), type: \(SwiftSource.stringLiteral(spec.type.rawValue))) { bunting in"
                )
                out.line("        \(stringExpression(spec))")
                out.line("    },")
            }
            out.line("]")
        }
        out.outdent()
        out.line("}")
    }

    // MARK: Expressions

    private func writeDocComment(for spec: FlagSpec, includeType: Bool, to out: inout SourceWriter) {
        if let description = spec.description {
            for line in SwiftSource.commentLines(description) {
                out.line(line.isEmpty ? "///" : "/// \(line)")
            }
        }
        out.line("/// Flag key: `\(SwiftSource.commentSafe(spec.key))`")
        if includeType {
            out.line("/// Type: `\(spec.type.rawValue)`")
        }
    }

    /// The flag read on `receiver`, e.g. `bunting.bool("k", default: true)`.
    private func readExpression(_ spec: FlagSpec, receiver: String) -> String {
        let key = SwiftSource.stringLiteral(spec.key)
        switch spec.defaultValue {
        case .bool: return "\(receiver).bool(\(key), default: \(literal(spec.defaultValue)))"
        case .string: return "\(receiver).string(\(key), default: \(literal(spec.defaultValue)))"
        case .int: return "\(receiver).int(\(key), default: \(literal(spec.defaultValue)))"
        case .double: return "\(receiver).double(\(key), default: \(literal(spec.defaultValue)))"
        case .date: return "\(receiver).date(\(key), default: \(literal(spec.defaultValue)))"
        case .json: return "\(receiver).jsonData(\(key))"
        }
    }

    /// The flag's current value rendered as a String, for `allFlags`.
    private func stringExpression(_ spec: FlagSpec) -> String {
        let read = readExpression(spec, receiver: "bunting")
        switch spec.defaultValue {
        case .bool, .int, .double: return "String(\(read))"
        case .string: return read
        case .date: return "ISO8601DateFormatter().string(from: \(read))"
        case .json: return "\(read).flatMap { String(data: $0, encoding: .utf8) } ?? \"<nil>\""
        }
    }

    /// `jsonData` has no default parameter, so JSON descriptors default to nil.
    private func descriptorDefault(_ spec: FlagSpec) -> String {
        if case .json = spec.defaultValue { return "nil" }
        return literal(spec.defaultValue)
    }

    private func literal(_ value: TypedDefault) -> String {
        switch value {
        case .bool(let bool): return bool ? "true" : "false"
        case .string(let string): return SwiftSource.stringLiteral(string)
        case .int(let int): return String(int)
        case .double(let double): return SwiftSource.doubleLiteral(double)
        case .date(let date):
            return "Date(timeIntervalSince1970: \(SwiftSource.doubleLiteral(date.timeIntervalSince1970)))"
        case .json(let json): return SwiftSource.stringLiteral(json)
        }
    }
}

/// Accumulates generated source with four-space indentation.
struct SourceWriter {
    private(set) var text = ""
    private var level = 0

    mutating func line(_ content: String = "") {
        if content.isEmpty {
            text += "\n"
        } else {
            text += String(repeating: "    ", count: level) + content + "\n"
        }
    }

    mutating func indent() { level += 1 }
    mutating func outdent() { level -= 1 }
}
