import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class SortKeyTests: XCTestCase {
    private struct Cases: Decodable {
        struct Between: Decodable { let lower: String?, upper: String?, expected: String }
        struct Seed: Decodable { let seconds: Int64, expected: String }
        struct Legacy: Decodable { let order: Double, expected: String }
        let between: [Between]
        let seeds: [Seed]
        let legacy: [Legacy]
    }

    private func cases() throws -> Cases {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sort-key-cases.json", withExtension: nil, subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url))
    }

    private func key(_ text: String?) throws -> SortKey? { try text.map { try XCTUnwrap(SortKey($0), $0) } }

    func testTheSharedBetweenCases() throws {
        for item in try cases().between {
            XCTAssertEqual(SortKey.between(try key(item.lower), try key(item.upper)).rawValue, item.expected, "\(item)")
        }
    }

    func testTheSharedSeedCases() throws {
        for item in try cases().seeds { XCTAssertEqual(SortKey(seconds: item.seconds).rawValue, item.expected, "\(item)") }
    }

    func testTheSharedLegacyCases() throws {
        for item in try cases().legacy { XCTAssertEqual(SortKey(legacyOrder: item.order).rawValue, item.expected, "\(item)") }
    }

    func testAKeyIsDigitsThatDoNotEndInTheLowestDigit() {
        XCTAssertNil(SortKey(""))
        XCTAssertNil(SortKey("a0"))
        XCTAssertNil(SortKey("a-1"))
        XCTAssertNotNil(SortKey("0a"))
    }

    func testKeysCompareByBytes() throws {
        let keys = ["a", "Z", "9", "1V", "1", "z", "A"].compactMap(SortKey.init)
        XCTAssertEqual(keys.sorted().map(\.rawValue), ["1", "1V", "9", "A", "Z", "a", "z"])
    }

    func testAKeyIsAPlainStringInJSON() throws {
        let data = try JSONEncoder().encode([try XCTUnwrap(SortKey("a1V"))])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["a1V"]"#)
        XCTAssertThrowsError(try JSONDecoder().decode([SortKey].self, from: Data(#"["a0"]"#.utf8)))
    }

    func testALaterTimeGivesASmallerSeedAndTheSeedsHaveOneWidth() {
        XCTAssertLessThan(SortKey(seconds: 1_700_000_001), SortKey(seconds: 1_700_000_000))
        XCTAssertEqual(Set([0, 1, 1_700_000_000, 7_258_118_400].map { SortKey(seconds: $0).rawValue.count }).count, 1)
    }

    func testTheLegacyKeysKeepTheOrderOfTheNumbers() {
        let numbers: [Double] = [-1e300, -2.5, -1, -0.5, 0, 0.25, 0.5, 1, 2, 1e9, 1e300, .greatestFiniteMagnitude]
        let keys = numbers.map(SortKey.init(legacyOrder:))
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(SortKey(legacyOrder: -0.0), SortKey(legacyOrder: 0))
        XCTAssertEqual(SortKey(legacyOrder: .nan), SortKey(legacyOrder: 0))
    }

    func testBetweenIsStrictlyBetweenWhateverTheBounds() {
        let keys = ["1", "1V", "2", "V", "Vz", "W", "zz", "0V", "00V", "a1", "a1V", "a2"].compactMap(SortKey.init).sorted()
        let ends = [nil] + keys.map(Optional.some)
        for (index, lower) in ends.enumerated() {
            for upper in ends.dropFirst(index + (lower == nil ? 0 : 1)) {
                let middle = SortKey.between(lower, upper)
                if let lower { XCTAssertLessThan(lower, middle) }
                if let upper { XCTAssertLessThan(middle, upper) }
                XCTAssertNotEqual(middle.rawValue.last, "0")
            }
        }
    }

    func testSpreadGivesIncreasingKeysBetweenTheBounds() throws {
        let lower = try XCTUnwrap(SortKey("1")), upper = try XCTUnwrap(SortKey("11"))
        let keys = SortKey.spread(9, between: lower, and: upper)
        XCTAssertEqual(keys.count, 9)
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertEqual(Set(keys).count, 9)
        XCTAssertLessThan(lower, keys[0])
        XCTAssertLessThan(keys[8], upper)
        XCTAssertEqual(SortKey.spread(0, between: lower, and: upper), [])
    }

    /// Every new key ends in its 2 random digits, whatever the bounds are, even where `between` alone gives a prefix of the
    /// upper bound, as in `between(nil, "1ab")`.
    func testEveryNewKeyHasItsTwoRandomDigitsAndStaysStrictlyBetweenTheBounds() {
        let keys = ["1", "1V", "1V01", "1ab", "2", "V", "Vz", "W", "zz", "0V", "00V", "01", "a1", "a1V", "a2", "10001"].compactMap(SortKey.init).sorted()
        let ends = [nil] + keys.map(Optional.some)
        for (index, lower) in ends.enumerated() {
            for upper in ends.dropFirst(index + (lower == nil ? 0 : 1)) {
                for seed in UInt64(1)...6 {
                    for count in [1, 4] {
                        let made = SortKey.newKeys(count, between: lower, and: upper, .seeded(seed))
                        XCTAssertEqual(made.count, count)
                        XCTAssertEqual(made, made.sorted())
                        XCTAssertEqual(Set(made).count, count)
                        if let lower { XCTAssertLessThan(lower, made[0], "\(lower) \(String(describing: upper))") }
                        if let upper { XCTAssertLessThan(made[count - 1], upper, "\(String(describing: lower)) \(upper)") }
                        for key in made {
                            XCTAssertGreaterThanOrEqual(key.rawValue.count, 3, "\(key) keeps its 2 random digits")
                            XCTAssertNotEqual(key.rawValue.last, "0")
                        }
                    }
                    // The one new key ends in the first 2 digits that the source draws.
                    let source = SortKey.DigitSource.seeded(seed)
                    let first = source.next() % 62, second = 1 + source.next() % 61
                    let suffix = String(decoding: [SortKey.digits[first], SortKey.digits[second]], as: UTF8.self)
                    XCTAssertTrue(SortKey.newKeys(1, between: lower, and: upper, .seeded(seed))[0].rawValue.hasSuffix(suffix))
                }
            }
        }
    }

    func testTwoHostsThatPlaceInOneGapGetDifferentKeys() {
        let a = SortKey.newKeys(1, between: nil, and: nil, .seeded(1))[0]
        let b = SortKey.newKeys(1, between: nil, and: nil, .seeded(2))[0]
        XCTAssertNotEqual(a, b)
    }

    /// 200 moves into the gap that the last move made: every key is strictly between, and the key grows by about one
    /// digit for each 5 moves (the width of a gap halves each time and a digit holds log2(62) bits).
    func testManyMovesIntoOneGapStayStrictlyBetweenAndTheKeysGrowSlowly() throws {
        let source = SortKey.DigitSource.seeded(42)
        let low = try XCTUnwrap(SortKey("1")), high = try XCTUnwrap(SortKey("2"))
        var lower = low, upper = high
        var lengths: [Int] = []
        for move in 0..<200 {
            let key = SortKey.newKeys(1, between: lower, and: upper, source)[0]
            XCTAssertLessThan(lower, key)
            XCTAssertLessThan(key, upper)
            if move.isMultiple(of: 2) { lower = key } else { upper = key }
            lengths.append(key.rawValue.count)
        }
        print("sort key length after 1, 10, 50, 100, 200 moves into one gap: \(lengths[0]), \(lengths[9]), \(lengths[49]), \(lengths[99]), \(lengths[199])")
        XCTAssertLessThan(lengths[199], 90)
        // Always the same side: the worst case for the length.
        var edge = try XCTUnwrap(SortKey("1"))
        for _ in 0..<200 {
            let key = SortKey.newKeys(1, between: edge, and: high, source)[0]
            XCTAssertLessThan(edge, key)
            XCTAssertLessThan(key, high)
            edge = key
        }
        print("one-sided: \(edge.rawValue.count) digits after 200 moves")
    }

    // MARK: - The common path: New Topic and Bench

    private func line(_ transaction: TopicTransaction) -> SortKey { transaction.benchLine!.place }

    private func board(cards: Int = 0) throws -> TopicTransaction {
        var transaction = TopicTransaction(records: [])
        transaction.benchLine = BenchLinePlace(order: 0, sortKey: try XCTUnwrap(SortKey("V")))
        for index in 0..<cards { try transaction.create(TopicRecord(id: "seed\(index)")) }
        return transaction
    }

    /// New Topic goes last above the Bench line, and nothing else moves. The key of the new card grows by about a digit
    /// for each factor of 62 in the count, not for each 2: the gap by the line is not halved each time.
    func testNewTopicsKeepTheirKeysShort() throws {
        var transaction = try board()
        var lengths: [Int: Int] = [:]
        for index in 1...1000 {
            let before = Dictionary(uniqueKeysWithValues: transaction.records.map { ($0.id, $0.sortKey) })
            try transaction.create(TopicRecord(id: "t\(index)"))
            let key = try XCTUnwrap(transaction.records.first { $0.id == "t\(index)" }?.sortKey)
            XCTAssertLessThan(key, line(transaction))
            XCTAssertGreaterThanOrEqual(key.rawValue.count, 3)
            for record in transaction.records where record.id != "t\(index)" { XCTAssertEqual(record.sortKey, before[record.id]!) }
            lengths[index] = key.rawValue.count
        }
        let keys = transaction.records.compactMap(\.sortKey)
        XCTAssertEqual(keys.count, 1000)
        XCTAssertEqual(Set(keys).count, 1000)
        print("sort key length after 1, 10, 300, 1000 New Topics: \(lengths[1]!), \(lengths[10]!), \(lengths[300]!), \(lengths[1000]!)")
        // The middle gave 59 digits after 300, and a step at the shortest length gave 11 to 15.
        XCTAssertLessThanOrEqual(lengths[300]!, 9)
        XCTAssertLessThanOrEqual(lengths[1000]!, 9)
    }

    /// Bench goes first below the line: 300 Benches of the cards that sit above it.
    func testBenchingKeepsTheKeysShort() throws {
        var transaction = try board(cards: 300)
        var longest = 0
        for index in 0..<300 {
            let id = BoardCardID.topic("seed\(index)")
            try transaction.bench(id)
            let key = try XCTUnwrap(transaction.records.first { $0.id == "seed\(index)" }?.sortKey)
            XCTAssertGreaterThan(key, line(transaction))
            XCTAssertEqual(transaction.cut.below.first?.id, id)
            longest = max(longest, key.rawValue.count)
        }
        print("longest sort key after 300 Benches: \(longest)")
        XCTAssertLessThanOrEqual(longest, 9)
    }

    /// Pin puts a card last among the Pinned cards: the open end above.
    func testPinningManyCardsKeepsTheKeysShort() throws {
        var transaction = try board(cards: 300)
        for index in 0..<300 { try transaction.pin(.topic("seed\(index)"), true) }
        let keys = transaction.cut.pinned.compactMap(\.sortKey)
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertLessThanOrEqual(keys.map(\.rawValue.count).max()!, 9)
    }

    func testAPackedKeyIsNextToItsNeighborAndStaysStrictlyBetweenTheBounds() {
        let keys = ["1", "1V", "1V01", "1ab", "2", "V", "Vz", "W", "zz", "0V", "01", "a1", "a1V", "a2", "10001"].compactMap(SortKey.init).sorted()
        let ends = [nil] + keys.map(Optional.some)
        for (index, lower) in ends.enumerated() {
            for upper in ends.dropFirst(index + (lower == nil ? 0 : 1)) {
                for packing in [SortKey.Packing.againstLower, .againstUpper] {
                    for seed in UInt64(1)...4 {
                        let key = SortKey.newKeys(1, between: lower, and: upper, .seeded(seed), packing: packing)[0]
                        if let lower { XCTAssertLessThan(lower, key, "\(lower) \(String(describing: upper)) \(packing)") }
                        if let upper { XCTAssertLessThan(key, upper, "\(String(describing: lower)) \(upper) \(packing)") }
                        XCTAssertGreaterThanOrEqual(key.rawValue.count, 3)
                    }
                }
            }
        }
        let next = SortKey.newKeys(1, between: SortKey("a1"), and: SortKey("a2"), .seeded(1), packing: .againstLower)[0]
        XCTAssertTrue(next.rawValue.hasPrefix("a1"), "\(next) is above a1 and below a2, in the room of a1")
        XCTAssertEqual(next.rawValue.count, 6, "a1, 2 digits of a wider counter, 2 random digits")
    }

    // MARK: - Growth by the count of cards, as the keys alone

    private let farLine = SortKey("V")!

    /// Keys of one card each, by the rule of New Topic, Bench and Unbench: the last key above the line, the first key
    /// below it. Returns the longest key made.
    /// A move to the end of the cards above the line takes the middle, so its key is long, and the next New Topic counts
    /// up from that long key: its wider counter must not double the length each time.
    func testNewTopicsAfterMovesToTheEndDoNotDoubleTheirKeys() {
        let source = SortKey.DigitSource.seeded(7)
        var last: SortKey?, longest = 0
        for _ in 0..<1_000 {
            let created = SortKey.newKeys(1, between: last, and: farLine, source, packing: .againstLower)[0]
            let moved = SortKey.newKeys(1, between: created, and: farLine, source)[0]
            XCTAssertLessThan(created, moved)
            XCTAssertLessThan(moved, farLine)
            last = moved
            longest = max(longest, created.rawValue.count, moved.rawValue.count)
        }
        print("longest key after 1,000 New Topics and moves to the end: \(longest)")
        XCTAssertLessThan(longest, 400)
    }

    private func longestKeys(_ operations: Int, seed: UInt64, _ choose: (inout UInt64) -> Int) -> Int {
        let source = SortKey.DigitSource.seeded(seed)
        var above: [SortKey] = [], below: [SortKey] = []
        var longest = 0, state = seed
        for _ in 0..<operations {
            switch choose(&state) {
            case 0:
                let key = SortKey.newKeys(1, between: above.last, and: farLine, source, packing: .againstLower)[0]
                above.append(key); longest = max(longest, key.rawValue.count)
            case 1 where !above.isEmpty:
                above.removeLast()
                let key = SortKey.newKeys(1, between: farLine, and: below.first, source, packing: .againstUpper)[0]
                below.insert(key, at: 0); longest = max(longest, key.rawValue.count)
            case 2 where !below.isEmpty:
                below.removeFirst()
                let key = SortKey.newKeys(1, between: above.last, and: farLine, source, packing: .againstLower)[0]
                above.append(key); longest = max(longest, key.rawValue.count)
            default: break
            }
            if let last = above.last { XCTAssertLessThan(last, farLine) }
            if let first = below.first { XCTAssertGreaterThan(first, farLine) }
        }
        XCTAssertEqual(above, above.sorted())
        XCTAssertEqual(below, below.sorted())
        return longest
    }

    func testTenThousandNewTopicsKeepTheirKeysShort() {
        let longest = longestKeys(10_000, seed: 1) { _ in 0 }
        print("longest sort key after 10,000 New Topics: \(longest)")
        XCTAssertLessThanOrEqual(longest, 12)
    }

    func testTenThousandBenchesKeepTheirKeysShort() {
        // The cards above the line are made first, so each Bench has a card to take.
        let source = SortKey.DigitSource.seeded(2)
        var above: [SortKey] = []
        for _ in 0..<10_000 { above.append(SortKey.newKeys(1, between: above.last, and: farLine, source, packing: .againstLower)[0]) }
        var below: [SortKey] = []
        var longest = 0
        for _ in 0..<10_000 {
            let key = SortKey.newKeys(1, between: farLine, and: below.first, source, packing: .againstUpper)[0]
            XCTAssertLessThan(farLine, key)
            if let first = below.first { XCTAssertLessThan(key, first) }
            below.insert(key, at: 0)
            longest = max(longest, key.rawValue.count)
        }
        print("longest sort key after 10,000 Benches: \(longest)")
        XCTAssertLessThanOrEqual(longest, 12)
    }

    func testTenThousandMixedNewTopicsBenchesAndUnbenchesKeepTheirKeysShort() {
        for seed in UInt64(1)...3 {
            let longest = longestKeys(10_000, seed: seed) { state in
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % 3)
            }
            print("longest sort key after 10,000 mixed operations, seed \(seed): \(longest)")
            XCTAssertLessThanOrEqual(longest, 12)
        }
    }
}
