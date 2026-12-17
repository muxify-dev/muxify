import Foundation

// The one-time move from the three sections of the old Board to the Bench line (ADR 0106). Protocol 3 deletes this
// file with the `guest` columns and the `open_places` table that it reads.
extension TopicTable {
    /// Gives an Environment its first Bench line, on every open, and does nothing once `bench_line` has its row. The
    /// line goes after the last card that the old Board showed, so no card changes its order unless no finite order fits
    /// there. A fresh database has no card, so its line is one row with the order -1. The row has no sort key: the next
    /// import gives it one (`importSortKeys`).
    static func importBenchLine(_ connection: SQLiteConnection, _ paths: MuxifyPaths, report: (String) -> Void) throws {
        guard try connection.query("SELECT COUNT(*) FROM bench_line") { $0.int(0) }.first == 0 else { return }
        let (records, boardSessions) = try cards(connection)
        let guests = Set(try connection.query("SELECT id FROM topics WHERE guest = 1") { BoardCardID.topic($0.text(0) ?? "") }
                         + (try connection.query("SELECT id FROM board_sessions WHERE guest = 1") { BoardCardID.session($0.text(0) ?? "") }))
        let openPlaces = try connection.query(#"SELECT "order" FROM open_places"#) { $0.double(0) }
        var places = Config.Topics.importedInPlayDefault
        if case .success(let config) = Config.load(path: paths.configFile.path, read: { try? String(contentsOfFile: $0, encoding: .utf8) }) {
            places = config.topics.importedInPlay ?? places
        }
        let zone = TopicOrder.sorted(BoardCard.all(records: records, boardSessions: boardSessions)).filter { !$0.isPinned }
        let above = cardsAboveInTheOldSections(zone, guests: guests, openPlaceOrders: openPlaces, places: places)
        let line = lineOrder(afterCard: above - 1, in: zone.map(\.number))
        if line.renumbered {
            for (card, number) in zip(zone, line.cardNumbers) {
                switch card {
                case .topic(let record): try connection.execute(#"UPDATE topics SET "order" = ? WHERE id = ?"#, number, record.id)
                case .session(let boardSession): try connection.execute(#"UPDATE board_sessions SET "order" = ? WHERE id = ?"#, number, boardSession.id)
                }
            }
        }
        try connection.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, line.number)
    }

    /// The number of the Bench line after the card at `last` of `numbers`, the numbers of the cards in order, or before the
    /// first card for -1: strictly between the two neighbors, so no card changes its number. When no number fits, because
    /// the neighbors are equal or have no room between them, each card gets its place as its number and the line the
    /// number half a place after the card at `last`.
    private static func lineOrder(afterCard last: Int, in numbers: [Double]) -> (number: Double, renumbered: Bool, cardNumbers: [Double]) {
        let before = last >= 0 ? numbers[last] : nil
        let after = last + 1 < numbers.count ? numbers[last + 1] : nil
        let number: Double
        switch (before, after) {
        case (nil, nil): number = -1
        case (let before?, nil): number = before + 1
        case (nil, let after?): number = after - 1
        case (let before?, let after?): number = before / 2 + after / 2
        }
        let fits = number.isFinite && before.map { $0 < number } ?? true && after.map { number < $0 } ?? true
        guard fits else { return (Double(last) + 0.5, true, numbers.indices.map(Double.init)) }
        return (number, false, numbers)
    }

    /// How many of `zone`, the open cards that are not Pinned in order, the old Board showed: the count up to the last
    /// card that it showed. A card that is not a Guest took an In Play place while `places` remained, an Open Place in
    /// `openPlaceOrders` took one too, a Board Session past the last place counted as a Guest, and a Guest showed.
    private static func cardsAboveInTheOldSections(_ zone: [BoardCard], guests: Set<BoardCardID>, openPlaceOrders: [Double],
                                                   places: Int) -> Int {
        var free = places
        var above = 0
        var pendingPlaces = openPlaceOrders.filter(\.isFinite).sorted()[...]
        for (index, card) in zone.enumerated() {
            while let place = pendingPlaces.first, place < card.number {
                pendingPlaces = pendingPlaces.dropFirst()
                if free > 0 { free -= 1 }
            }
            if guests.contains(card.id) { above = index + 1 }
            else if free > 0 {
                free -= 1
                above = index + 1
            } else if case .session = card { above = index + 1 }
        }
        return above
    }
}
