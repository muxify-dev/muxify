import Foundation

// The move from the `order` number to the sort key (ADR 0138): every open card and the Bench line get their first key.
extension TopicTable {
    /// Gives each open card and the Bench line a sort key, on every open, and does nothing while none lacks one.
    ///
    /// With no key anywhere, as at the first open after the update, each Board keeps the order it shows now: the Pinned
    /// cards, then the cards above the Bench line, the line, and the cards below it, each as today's sort puts them (by
    /// `order`, then creation, newest first, then id). A Topic with a creation time starts from `SortKey(seconds:)` of it.
    /// A Board Session, a Topic with no time and the Bench line start from nothing. The cards that start from nothing, and
    /// those whose seeds are not in increasing order, get keys between their neighbors (`TopicOrder.numbering`), so the
    /// keys sort exactly as the Board shows. `order` stays as it is: it is already right.
    ///
    /// With a key on some rows, an older build added a card: each card with no key goes last above the Bench line, as
    /// New Topic does, and the keys of the others stay. A Settled Topic needs no key. The Bench line with no key means
    /// an older build moved it, so the keys start again from `order`.
    static func importSortKeys(_ connection: SQLiteConnection, _ paths: MuxifyPaths, report: (String) -> Void,
                               digits: SortKey.DigitSource = .system) throws {
        guard try connection.query("""
            SELECT (SELECT COUNT(*) FROM topics WHERE sort_key IS NULL AND settled_at IS NULL)
                 + (SELECT COUNT(*) FROM board_sessions WHERE sort_key IS NULL)
                 + (SELECT COUNT(*) FROM bench_line WHERE sort_key IS NULL)
            """) { $0.int(0) }.first != 0 else { return }
        guard let line = try connection.query(#"SELECT "order", sort_key FROM bench_line LIMIT 1"#) { ($0.double(0), $0.text(1)) }.first else {
            return
        }
        let (records, boardSessions) = try cards(connection)
        let open = BoardCard.all(records: records, boardSessions: boardSessions).filter { $0.isOpen }
        let lineKey = line.1.flatMap(SortKey.init)
        let keyed = open.filter { $0.sortKey != nil }
        let keys: [BoardCardID: SortKey]
        var newLine: SortKey?
        if let lineKey, !keyed.isEmpty {
            keys = keysForTheCardsWithNone(open, line: lineKey, digits: digits)
        } else {
            (keys, newLine) = keysFromTheOrder(open, line: SortKey(legacyOrder: line.0), digits: digits)
        }
        for (id, key) in keys {
            switch id {
            case .topic(let id): try connection.execute("UPDATE topics SET sort_key = ? WHERE id = ?", key.rawValue, id)
            case .session(let id): try connection.execute("UPDATE board_sessions SET sort_key = ? WHERE id = ?", key.rawValue, id)
            }
        }
        if let newLine { try connection.execute("UPDATE bench_line SET sort_key = ?", newLine.rawValue) }
    }

    /// The key of every open card and of the Bench line, from the order that the Board shows now, as the numbers give it.
    private static func keysFromTheOrder(_ open: [BoardCard], line: SortKey, digits: SortKey.DigitSource) -> ([BoardCardID: SortKey], SortKey?) {
        // Without keys, the sort reads the number of each card, as the sort of an older Muxify did.
        let shown = BenchLineCut(open.map(\.withoutKey), line: line)
        func seed(_ card: BoardCard) -> BoardCard {
            guard case .topic(var record) = card, let seconds = record.createdAt.flatMap(seconds) else { return card }
            record.sortKey = SortKey(seconds: seconds)
            return .topic(record)
        }
        let pinned = shown.pinned.map(seed)
        let above = shown.above.map(seed), below = shown.below.map(seed)
        let unseeded = Set((pinned + above + below).filter { $0.sortKey == nil }.map { TopicOrder.SlotID.card($0.id) })
        var keys: [BoardCardID: SortKey] = [:]
        for card in pinned + above + below { keys[card.id] = card.sortKey }
        let pinnedChange = TopicOrder.numbering(pinned.map(TopicOrder.Slot.card), moved: unseeded, digits: digits)
        let restChange = TopicOrder.numbering(above.map(TopicOrder.Slot.card) + [.line(line)] + below.map(TopicOrder.Slot.card),
                                              moved: unseeded.union([.line]), digits: digits)
        for entry in pinnedChange.entries + restChange.entries { keys[entry.id] = entry.sortKey }
        return (keys, restChange.benchLine)
    }

    /// The key of each card of `open` that has none, each last above the Bench line, in the order that its number gives.
    private static func keysForTheCardsWithNone(_ open: [BoardCard], line: SortKey, digits: SortKey.DigitSource) -> [BoardCardID: SortKey] {
        var placed = open.filter { $0.sortKey != nil }
        var keys: [BoardCardID: SortKey] = [:]
        for card in TopicOrder.sorted(open.filter { $0.sortKey == nil }) {
            let cut = BenchLineCut(placed, line: line)
            let change = card.isPinned ? TopicOrder.inserting(card, in: cut, digits: digits) : TopicOrder.placingLastAbove(card, in: cut, digits: digits)
            for entry in change.entries {
                placed.removeAll { $0.id == entry.id }
                placed.append(entry)
                keys[entry.id] = entry.sortKey
            }
        }
        return keys
    }

    private static func seconds(_ text: String) -> Int64? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (plain.date(from: text) ?? fractional.date(from: text)).map { Int64($0.timeIntervalSince1970.rounded(.down)) }
    }
}
