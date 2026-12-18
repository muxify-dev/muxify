import Foundation

// The move from the `order` number to the sort key (ADR 0138).
extension TopicTable {
    /// Makes the sort keys agree with `order`, on every open, and writes only what changes. Each Board is walked in the
    /// order that `order` gives; a card with no valid key starts from its creation time, and the walk of the gaps
    /// (`TopicOrder.fillingGaps`) gives a new key to each card that has none and to each whose key is out of order, which
    /// is what an older build leaves when it moves a card. The save then mirrors `order` from the result.
    static func importSortKeys(_ connection: SQLiteConnection, digits: SortKey.DigitSource = .system) throws {
        let start = try contents(connection)
        guard let line = start.benchLine else { throw Failure.noBenchLine }
        let cards = Dictionary(uniqueKeysWithValues: BoardCard.all(records: start.records, boardSessions: start.boardSessions).map { ($0.id, $0) })
        let shown = BenchLineCut(cards.values.filter(\.isOpen).map(\.withoutKey), line: SortKey(legacyOrder: line.order))
        func key(of id: TopicOrder.SlotID) -> SortKey? {
            guard case .card(let id) = id else { return line.sortKey }
            guard let card = cards[id] else { return nil }
            if let key = card.sortKey { return key }
            guard case .topic(let record) = card, let seconds = record.createdAt.flatMap(seconds) else { return nil }
            return SortKey(seconds: seconds)
        }
        // One key serves one card, in the Pinned cards and in the rest: a key that the first walk gave is no input of the
        // second, and a key that the second gives again is drawn again.
        func walk(_ ids: [TopicOrder.SlotID], taken: Set<SortKey>) -> [TopicOrder.SlotID: SortKey] {
            let entries = ids.map { (key: key(of: $0).flatMap { taken.contains($0) ? nil : $0 }, moved: false) }
            var keys: [SortKey] = []
            var attempts = 0
            repeat {
                let changed = TopicOrder.fillingGaps(entries) { own, lower, upper in
                    SortKey.newKeys(own.count, between: lower, and: upper, digits)
                }!
                keys = entries.indices.map { changed[$0] ?? entries[$0].key! }
                attempts += 1
            } while attempts < 16 && keys.contains(where: taken.contains)
            return Dictionary(uniqueKeysWithValues: zip(ids, keys))
        }
        let pinned = walk(shown.pinned.map { TopicOrder.SlotID.card($0.id) }, taken: [])
        let keys = pinned.merging(walk(shown.above.map { .card($0.id) } + [.line] + shown.below.map { .card($0.id) },
                                       taken: Set(pinned.values))) { first, _ in first }
        var end = start
        for index in end.records.indices { end.records[index].sortKey = keys[.card(.topic(end.records[index].id))] ?? end.records[index].sortKey }
        for index in end.boardSessions.indices {
            end.boardSessions[index].sortKey = keys[.card(.session(end.boardSessions[index].id))] ?? end.boardSessions[index].sortKey
        }
        end.benchLine?.sortKey = keys[.line]
        try save(from: start, to: end, connection)
    }

    private static func seconds(_ text: String) -> Int64? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (plain.date(from: text) ?? fractional.date(from: text)).map { Int64($0.timeIntervalSince1970.rounded(.down)) }
    }
}
