import Foundation

/// The `order` number that an older build and an older peer sort by, kept in step with the sort keys (ADR 0138). Each
/// write of the order passes through here, so that `order` stays the card's place as a number: the Pinned cards in one
/// scale, and the other cards and the Bench line in another.
package enum OrderMirror {
    /// `contents` with the `order` of each open card and of the Bench line in the shown order of the keys. A card whose
    /// key this write changed is a mover, and the walk of the gaps (`TopicOrder.fillingGaps`) gives it a number between
    /// its staying neighbors, keeping its own when that fits.
    static func keeping(_ contents: TopicContents, after previous: TopicContents) -> TopicContents {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
        let before = Dictionary(uniqueKeysWithValues: BoardCard.all(records: previous.records, boardSessions: previous.boardSessions).map { ($0.id, $0.sortKey) })
        func entry(_ card: BoardCard) -> Entry { Entry(id: .card(card.id), number: card.order, moved: before[card.id].map { $0 != card.sortKey } ?? true) }
        var line: [Entry] = []
        if let benchLine = contents.benchLine {
            line = [Entry(id: .line, number: benchLine.order, moved: benchLine.sortKey != previous.benchLine?.sortKey)]
        }
        var numbers = numbering(cut.pinned.map(entry))
        numbers.merge(numbering(cut.above.map(entry) + line + cut.below.map(entry))) { first, _ in first }
        guard !numbers.isEmpty else { return contents }
        var result = contents
        for index in result.records.indices {
            if let number = numbers[.card(.topic(result.records[index].id))] { result.records[index].order = number }
        }
        for index in result.boardSessions.indices {
            if let number = numbers[.card(.session(result.boardSessions[index].id))] { result.boardSessions[index].order = number }
        }
        if let number = numbers[.line] { result.benchLine?.order = number }
        return result
    }

    /// The numbers for `zone`, the open cards that are not Pinned in order, and for the Bench line placed after the first
    /// `above` of them, on the scale of the cards' own numbers: the walk gives the line, a stored number that is not
    /// finite or out of order gets one too, and a gap that no number fits renumbers the zone 0, 1, 2… Each card whose
    /// number changes is in `cards`.
    package static func placingLine(in zone: [BoardCard], after above: Int) -> (cards: [BoardCardID: Double], line: Double) {
        let entries = zone[..<above].map { (key: Optional($0.number), moved: false) } + [(key: nil, moved: true)]
            + zone[above...].map { (key: Optional($0.number), moved: false) }
        let numbers = TopicOrder.fillingGaps(entries, fill: fill) ?? Dictionary(uniqueKeysWithValues: entries.indices.map { ($0, Double($0)) })
        let cards = zone.enumerated().compactMap { index, card in numbers[index < above ? index : index + 1].map { (card.id, $0) } }
        return (Dictionary(uniqueKeysWithValues: cards), numbers[above]!)
    }

    struct Entry {
        var id: TopicOrder.SlotID
        var number: Double?
        var moved: Bool
    }

    /// The new number of each entry of `entries`, which are in shown order, that does not keep its number. When no
    /// number fits, the entries are numbered 0, 1, 2… by place.
    static func numbering(_ entries: [Entry]) -> [TopicOrder.SlotID: Double] {
        let walk = entries.map { entry in (key: entry.number.flatMap { $0.isFinite ? $0 : nil }, moved: entry.moved) }
        guard let changed = TopicOrder.fillingGaps(walk, fill: fill) else {
            return Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, Double($0)) })
        }
        return Dictionary(uniqueKeysWithValues: changed.map { (entries[$0.key].id, $0.value) })
    }

    /// The numbers of the entries of one gap: their own when those already fit, else evenly spread between the bounds;
    /// nil when no finite numbers fit.
    static func fill(_ own: [Double?], _ lower: Double?, _ upper: Double?) -> [Double]? {
        if own.allSatisfy({ $0 != nil }), fits(own.map { $0! }, lower, upper) { return own.map { $0! } }
        let numbers: [Double]
        let count = own.count
        switch (lower, upper) {
        case (nil, nil): numbers = (0..<count).map { Double($0) - 1 }
        case (let lower?, nil): numbers = (0..<count).map { lower + Double($0 + 1) }
        case (nil, let upper?): numbers = (0..<count).map { upper - Double(count - $0) }
        case (let lower?, let upper?):
            numbers = (0..<count).map { index in
                let share = Double(index + 1) / Double(count + 1)
                return lower * (1 - share) + upper * share
            }
        }
        return fits(numbers, lower, upper) ? numbers : nil
    }

    /// Whether `numbers` are finite, strictly increasing and strictly between `lower` and `upper`.
    private static func fits(_ numbers: [Double], _ lower: Double?, _ upper: Double?) -> Bool {
        numbers.allSatisfy(\.isFinite) && zip(numbers, numbers.dropFirst()).allSatisfy { $0 < $1 }
            && numbers.first.map { first in lower.map { first > $0 } ?? true } ?? true
            && numbers.last.map { last in upper.map { last < $0 } ?? true } ?? true
    }
}
