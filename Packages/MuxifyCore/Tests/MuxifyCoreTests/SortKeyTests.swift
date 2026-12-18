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
}
