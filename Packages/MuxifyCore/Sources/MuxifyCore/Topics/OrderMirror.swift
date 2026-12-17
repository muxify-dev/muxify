import Foundation

/// The `order` number that an older build and an older peer sort by, kept in step with the sort keys (ADR 0138). The
/// Board sorts by key, and each write of the order passes through here, so that a card's `order` is its place as a
/// number as it was before the key: the Pinned cards in one scale, and the other cards and the Bench line in another.
enum OrderMirror {
    /// `contents` with the `order` of each open card and of the Bench line in step with the keys. The cards that already
    /// read in the shown order keep their number, so a move changes one card's number as it did before the key. A card
    /// whose number does not fit gets one strictly between its neighbors that keep theirs; when none fits, the cards of
    /// its scale are numbered 0, 1, 2… by place.
    static func keeping(_ contents: TopicContents, after previous: TopicContents) -> TopicContents {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine)
        // A card whose key this write changed is a card that moved: its number is the one that does not keep.
        let before = Dictionary(uniqueKeysWithValues: BoardCard.all(records: previous.records, boardSessions: previous.boardSessions).map { ($0.id, $0.sortKey) })
        func moved(_ card: BoardCard) -> Bool { before[card.id].map { $0 != card.sortKey } ?? true }
        func entry(_ card: BoardCard) -> Entry { Entry(id: .card(card.id), number: card.order, moved: moved(card)) }
        var numbers = numbering(cut.pinned.map(entry))
        numbers.merge(numbering(cut.above.map(entry)
                                + [Entry(id: .line, number: contents.benchLineOrder, moved: contents.benchLine != previous.benchLine)]
                                + cut.below.map(entry))) { first, _ in first }
        guard !numbers.isEmpty else { return contents }
        var result = contents
        for index in result.records.indices {
            if let number = numbers[.card(.topic(result.records[index].id))] { result.records[index].order = number }
        }
        for index in result.boardSessions.indices {
            if let number = numbers[.card(.session(result.boardSessions[index].id))] { result.boardSessions[index].order = number }
        }
        if let number = numbers[.line] { result.benchLineOrder = number }
        return result
    }

    private struct Entry {
        var id: TopicOrder.SlotID
        var number: Double?
        var moved: Bool
    }

    /// The new number of each entry of `entries`, which are in shown order, whose number is missing, not finite, not
    /// above the numbers before it, or that moved. An entry that is not in the result keeps its number.
    private static func numbering(_ entries: [Entry]) -> [TopicOrder.SlotID: Double] {
        let finite = entries.map { entry in entry.moved ? nil : entry.number.flatMap { $0.isFinite ? $0 : nil } }
        let candidates = finite.indices.filter { finite[$0] != nil }
        let staying = Set(TopicOrder.longestIncreasingRun(candidates.map { finite[$0]! }).map { candidates[$0] })
        guard staying.count < entries.count else { return [:] }
        var numbers: [TopicOrder.SlotID: Double] = [:]
        var start = 0
        while start < entries.count {
            guard !staying.contains(start) else {
                start += 1
                continue
            }
            let end = (start..<entries.count).first { staying.contains($0) } ?? entries.count
            let lower = start > 0 ? finite[start - 1] : nil, upper = end < entries.count ? finite[end] : nil
            // A card that moved keeps the number it has when that number already fits its place.
            let own = entries[start..<end].map { $0.number.flatMap { $0.isFinite ? $0 : nil } }
            if own.allSatisfy({ $0 != nil }), let first = own.first!, let last = own.last!,
               zip(own, own.dropFirst()).allSatisfy({ $0! < $1! }), lower.map({ first > $0 }) ?? true, upper.map({ last < $0 }) ?? true {
                start = end
                continue
            }
            guard let fitted = spread(end - start, between: lower, and: upper) else {
                return Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, Double($0)) })
            }
            for (offset, number) in fitted.enumerated() { numbers[entries[start + offset].id] = number }
            start = end
        }
        return numbers
    }

    /// `count` increasing, finite numbers strictly between `lower` and `upper`; nil when they do not fit. With neither
    /// bound the first number is -1.
    private static func spread(_ count: Int, between lower: Double?, and upper: Double?) -> [Double]? {
        let numbers: [Double]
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
        guard numbers.allSatisfy(\.isFinite), zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }),
              numbers.first.map({ first in lower.map { first > $0 } ?? true }) ?? true,
              numbers.last.map({ last in upper.map { last < $0 } ?? true }) ?? true else { return nil }
        return numbers
    }
}
