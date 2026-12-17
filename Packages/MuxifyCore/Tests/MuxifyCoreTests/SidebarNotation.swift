@testable import MuxifyCore

/// A Sidebar written as its cards in order, as the Board orders them (ADR 0106): `📌name` is Pinned, `~name` is a Board
/// Session, `|` is the Bench line. The cards before the line show; the cards after it wait. Each card and the line has
/// the order of its word's position.
struct SidebarNotation {
    var records: [TopicRecord] = []
    var boardSessions: [BoardSession] = []
    var line = TopicContents.lineAfterEveryCard
    var lineOrder: Double?

    init(_ sidebar: String) {
        for (order, word) in sidebar.split(separator: " ").enumerated() {
            var name = String(word)
            if name == "|" {
                line = SortKey(legacyOrder: Double(order))
                lineOrder = Double(order)
                continue
            }
            let pinned = name.hasPrefix("📌")
            if pinned { name.removeFirst() }
            if name.hasPrefix("~") {
                boardSessions.append(BoardSession(id: String(name.dropFirst()), order: Double(order), isPinned: pinned))
                continue
            }
            var record = TopicRecord(id: name, title: name)
            record.order = Double(order)
            record.isPinned = pinned
            records.append(record)
        }
    }

    var cards: [BoardCard] { BoardCard.all(records: records, boardSessions: boardSessions) }
    var cut: BenchLineCut<BoardCard> { BenchLineCut(cards, line: line) }

    var transaction: TopicTransaction {
        var transaction = TopicTransaction(records: records)
        transaction.boardSessions = boardSessions
        transaction.benchLine = line
        transaction.benchLineOrder = lineOrder
        return transaction
    }
}
