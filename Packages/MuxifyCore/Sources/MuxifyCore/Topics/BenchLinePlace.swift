import Foundation

/// The Bench line's stored place (ADR 0106, 0138), in the shape of a card's: the `order` that an older Muxify and an
/// older peer read, and the sort key that this Host sorts by. A Topic record and a Board Session hold the same two.
public struct BenchLinePlace: Equatable, Sendable {
    public var order: Double
    /// Nil when the row came from a peer or a build that has only `order`.
    public var sortKey: SortKey?

    public init(order: Double, sortKey: SortKey? = nil) {
        self.order = order
        self.sortKey = sortKey
    }

    /// The place as the sort reads it: the sort key, or the key of the number.
    public var place: SortKey { SortKey.place(key: sortKey, order: order) }
}
