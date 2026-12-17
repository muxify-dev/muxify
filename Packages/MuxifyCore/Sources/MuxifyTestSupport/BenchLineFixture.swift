import MuxifyCore

/// Cards and a Bench line for a test that names the line by how many cards are above it, as `topics.in_play` once did.
public struct BenchLineFixture {
    public var records: [TopicRecord]
    public var boardSessions: [BoardSession]
    public var benchLine: SortKey
    public var benchLineOrder: Double

    /// The line goes after the first `above` cards that are not Pinned, with an order between its two neighbors. The cards
    /// take the orders 0, 1, 2… only when the two neighbors leave no order between them. No card has a sort key: the Board
    /// reads the keys of the orders, as it does for a peer that sends only orders.
    public init(records: [TopicRecord], boardSessions: [BoardSession] = [], above: Int) {
        self.records = records
        self.boardSessions = boardSessions
        let zone = TopicOrder.sorted(BoardCard.all(records: records, boardSessions: boardSessions)).filter { !$0.isPinned }
        let index = min(max(above, 0), zone.count)
        func order(_ card: BoardCard) -> Double { card.order.flatMap { $0.isFinite ? $0 : nil } ?? 0 }
        let lower = index > 0 ? order(zone[index - 1]) : nil, upper = index < zone.count ? order(zone[index]) : nil
        let number: Double
        switch (lower, upper) {
        case (nil, nil): number = -1
        case (let lower?, nil): number = lower + 1
        case (nil, let upper?): number = upper - 1
        case (let lower?, let upper?) where lower < upper: number = lower / 2 + upper / 2
        default:
            for (position, card) in zone.enumerated() {
                switch card {
                case .topic(let record): self.records[self.records.firstIndex { $0.id == record.id }!].order = Double(position)
                case .session(let session): self.boardSessions[self.boardSessions.firstIndex { $0.id == session.id }!].order = Double(position)
                }
            }
            number = Double(index) - 0.5
        }
        benchLineOrder = number
        benchLine = SortKey(legacyOrder: number)
    }
}
