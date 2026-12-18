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
        // The line has no number yet; the shared walk (`TopicOrder.fillingGaps`) gives it one between its neighbors, and a
        // number to each card whose own is not in order.
        let entries = zone[..<above].map { (key: Optional($0.number), moved: false) } + [(key: nil, moved: true)]
            + zone[above...].map { (key: Optional($0.number), moved: false) }
        let numbers = TopicOrder.fillingGaps(entries, fill: OrderMirror.fill)
            ?? Dictionary(uniqueKeysWithValues: entries.indices.map { ($0, Double($0)) })
        for (index, card) in zone.enumerated() {
            guard let number = numbers[index < above ? index : index + 1] else { continue }
            switch card {
            case .topic(let record): try connection.execute(#"UPDATE topics SET "order" = ? WHERE id = ?"#, number, record.id)
            case .session(let boardSession): try connection.execute(#"UPDATE board_sessions SET "order" = ? WHERE id = ?"#, number, boardSession.id)
            }
        }
        try connection.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, numbers[above]!)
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
