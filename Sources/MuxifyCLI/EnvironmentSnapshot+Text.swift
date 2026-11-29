import MuxifyCore

extension EnvironmentSnapshot {
    /// The text form of `environment show`: a header for each section that has a line, then one tab-separated line
    /// for each Session or card. The cards above the Bench line, a "Bench line" row, and the cards below it follow the Pinned
    /// cards; `environment show` prints the form of the Bench line whatever form the snapshot has.
    var text: String {
        let names = Dictionary(sessions.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let labels = Dictionary(cards.compactMap { card -> (String, String)? in
            if case .topic(let topic, _, _) = card { return (topic.id, topic.label) }
            return nil
        }, uniquingKeysWith: { first, _ in first })
        func line(_ fields: [String]) -> String { fields.map(\.oneLineField).joined(separator: "\t") }
        func line(_ card: Card) -> String {
            switch card {
            case .topic(let topic, let mark, let sessions):
                return line(["topic", topic.id, topic.label, topic.state.rawValue, mark?.rawValue ?? "",
                             topic.tags.map(\.description).joined(separator: " "), sessions.map { names[$0] ?? $0 }.joined(separator: ",")])
            case .session(let session, let mark): return line(["session", session, names[session] ?? session, mark?.rawValue ?? ""])
            case .dormantSession(let id, let name): return line(["dormant session", id, name])
            // The stand-in that a reader without `board` gets for a Dormant Board Session; the CLI never holds one.
            case .openPlace(let id): return line(["dormant session", id])
            }
        }
        // The Bench line is a row of its own, so it prints when no card is above or below it.
        var sections: [(header: String, lines: [String], isRow: Bool)] = [
            ("Sessions", sessions.map { line([$0.id, $0.name, $0.mark?.rawValue ?? "", $0.topic.flatMap { labels[$0] } ?? ""]) }, false),
            ("Pinned", pinned.map(line), false),
        ]
        switch unpinned {
        case .benchLine(let above, let below):
            sections += [("Above the Bench line", above.map(line), false), ("Bench line", [], true), ("Below the Bench line", below.map(line), false)]
        case .inPlay(_, let places, let guests, let bench):
            // A snapshot of the `in_play` form, which a reader of that form holds, prints as the form of the Bench line.
            sections += [("Above the Bench line", (places + guests).map(line), false), ("Bench line", [], true),
                         ("Below the Bench line", bench.map(line), false)]
        }
        sections.append(("No Topic", noTopic.map { line([$0, names[$0] ?? $0]) }, false))
        return sections.filter { $0.isRow || !$0.lines.isEmpty }.map { ([$0.header] + $0.lines).joined(separator: "\n") + "\n" }.joined()
    }
}
