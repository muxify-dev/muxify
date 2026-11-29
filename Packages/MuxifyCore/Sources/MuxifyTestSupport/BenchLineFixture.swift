import MuxifyCore

/// Cards and a Bench line for a test that names the line by how many cards are above it, as `topics.in_play` once did.
public struct BenchLineFixture {
    public var records: [TopicRecord]
    public var boardSessions: [BoardSession]
    public var benchLine: Double

    /// The line goes after the first `above` cards that are not Pinned, with an order between its two neighbors. The cards
    /// take the orders 0, 1, 2… only when the two neighbors leave no order between them.
    public init(records: [TopicRecord], boardSessions: [BoardSession] = [], above: Int) {
        self.records = records
        self.boardSessions = boardSessions
        let zone = TopicOrder.sorted(BoardCard.all(records: records, boardSessions: boardSessions)).filter { !$0.isPinned }
        let index = min(max(above, 0), zone.count)
        func order(_ card: BoardCard) -> Double { card.order.flatMap { $0.isFinite ? $0 : nil } ?? 0 }
        let lower = index > 0 ? order(zone[index - 1]) : nil, upper = index < zone.count ? order(zone[index]) : nil
        switch (lower, upper) {
        case (nil, nil): benchLine = -1
        case (let lower?, nil): benchLine = lower + 1
        case (nil, let upper?): benchLine = upper - 1
        case (let lower?, let upper?) where lower < upper: benchLine = lower / 2 + upper / 2
        default:
            for (position, card) in zone.enumerated() {
                switch card {
                case .topic(let record): self.records[self.records.firstIndex { $0.id == record.id }!].order = Double(position)
                case .session(let session): self.boardSessions[self.boardSessions.firstIndex { $0.id == session.id }!].order = Double(position)
                }
            }
            benchLine = Double(index) - 0.5
        }
    }
}
