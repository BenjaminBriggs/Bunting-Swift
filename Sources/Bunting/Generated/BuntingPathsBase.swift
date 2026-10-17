import Foundation

/// Root container for generated flag descriptors.
/// Codegen will extend this type with nested namespaces and properties.
public struct BuntingPaths: Sendable {
    public let bunting: Bunting
    public init(bunting: Bunting) { self.bunting = bunting }
}

/// A descriptor for a typed flag.
///
/// Descriptors can be created and passed around from any isolation domain;
/// ``resolve`` is main-actor isolated because ``Bunting``'s flag accessors are.
public struct FlagDescriptor<T> {
    public let key: String
    public let defaultValue: T
    public let resolve: @MainActor (Bunting) -> T

    public init(key: String, defaultValue: T, resolve: @escaping @MainActor (Bunting) -> T) {
        self.key = key
        self.defaultValue = defaultValue
        self.resolve = resolve
    }
}

extension FlagDescriptor: Sendable where T: Sendable {}
