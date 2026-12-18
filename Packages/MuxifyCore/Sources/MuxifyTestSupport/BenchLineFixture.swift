import MuxifyCore

/// Cards and a Bench line for a test that names the line by how many cards are above it, as `topics.in_play` once did.
public struct BenchLineFixture {
    public var records: [TopicRecord]
    public var boardSessions: [BoardSession]
    public var benchLine: BenchLinePlace

    /// The line goes after the first `above` cards that are not Pinned, with an order between its two neighbors. The cards
    /// take the orders 0, 1, 2… only when the two neighbors leave no order between them. No card has a sort key: the Board
    /// reads the keys of the orders, as it does for a peer that sends only orders.
    public init(records: [TopicRecord], boardSessions: [BoardSession] = [], above: Int) {
        self.records = records
        self.boardSessions = boardSessions
        let zone = TopicOrder.sorted(BoardCard.all(records: records, boardSessions: boardSessions)).filter { !$0.isPinned }
        let index = min(max(above, 0), zone.count)
        func order(_ card: BoardCard) -> Double? { card.order.flatMap { $0.isFinite ? $0 : nil } ?? 0 }
        // The shared walk, with the line as the one entry that has no number.
        let entries = zone[..<index].map { (key: order($0), moved: false) } + [(key: nil, moved: true)]
            + zone[index...].map { (key: order($0), moved: false) }
        let numbers = TopicOrder.fillingGaps(entries, fill: OrderMirror.fill) ?? Dictionary(uniqueKeysWithValues: entries.indices.map { ($0, Double($0)) })
        for (position, card) in zone.enumerated() {
            guard let number = numbers[position < index ? position : position + 1] else { continue }
            switch card {
            case .topic(let record): self.records[self.records.firstIndex { $0.id == record.id }!].order = number
            case .session(let session): self.boardSessions[self.boardSessions.firstIndex { $0.id == session.id }!].order = number
            }
        }
        benchLine = BenchLinePlace(order: numbers[index]!)
    }
}
