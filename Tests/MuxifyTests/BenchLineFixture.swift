@testable import MuxifyCore

/// Cards and a Bench line for a test that names the line by how many cards are above it, as the old `topics.in_play` did.
struct BenchLineFixture {
    var records: [TopicRecord]
    var boardSessions: [BoardSession]
    var benchLine: Double

    /// The line goes after the first `above` cards that are not Pinned; the cards take new orders only when no order fits.
    init(records: [TopicRecord], boardSessions: [BoardSession] = [], above: Int) {
        self.records = records
        self.boardSessions = boardSessions
        let change = TopicOrder.placingFirstBenchLine(after: above, in: records.map(BoardCard.topic) + boardSessions.map(BoardCard.session))
        for changed in change.entries.records { self.records[self.records.firstIndex { $0.id == changed.id }!] = changed }
        for changed in change.entries.boardSessions { self.boardSessions[self.boardSessions.firstIndex { $0.id == changed.id }!] = changed }
        benchLine = change.entries.benchLineOrder!
    }
}
