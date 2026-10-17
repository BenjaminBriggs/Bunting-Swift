import Foundation

/// Simple model used by generated code to present all flags and their current values.
///
/// ``makeString`` is main-actor isolated because ``Bunting``'s flag accessors are.
public struct FlagListItem: Sendable {
    public let key: String
    public let type: String
    public let makeString: @MainActor (Bunting) -> String

    public init(key: String, type: String, makeString: @escaping @MainActor (Bunting) -> String) {
        self.key = key
        self.type = type
        self.makeString = makeString
    }
}
