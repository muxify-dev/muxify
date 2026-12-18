import Foundation

/// A card's place in the Board's order: a non-empty string of the digits `0-9A-Za-z` that never ends in the lowest digit
/// `0`, compared by bytes (ADR 0138). The order is one scale that every Host shares, so no Host renumbers the cards of
/// another: a key between two keys always exists, and making it changes no other key. The string reads as a fraction in
/// base 62, `0.d1d2d3…`, and a key that never ends in `0` has exactly one spelling.
public struct SortKey: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    static let base = digits.count
    private static let middle = digits[base / 2]

    /// The longest key that a peer may put a card at (ADR 0139): the Host's own keys stay far shorter (ADR 0138).
    public static let longestPut = 64

    /// A key from its text; nil when the text is empty, ends in `0`, or has a character that is not a digit.
    public init?(_ rawValue: String) {
        guard let last = rawValue.utf8.last, last != Self.digits[0], rawValue.utf8.allSatisfy(Self.digits.contains) else { return nil }
        self.rawValue = rawValue
    }

    private init(digits: [Int]) {
        rawValue = String(decoding: digits.map { Self.digits[$0] }, as: UTF8.self)
    }

    private var values: [Int] { rawValue.utf8.map { Int(Self.digitValue[$0]!) } }

    private static let digitValue = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })

    public var description: String { rawValue }

    public static func < (lhs: SortKey, rhs: SortKey) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let key = SortKey(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a sort key: \(text)"))
        }
        self = key
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    // MARK: - Between

    /// A key strictly between `lower` and `upper`; a nil end is open. Needs `lower < upper`. Deterministic: the middle
    /// digit where the two keys part, so `a0` and `a1` give `a0V`, and `a0` and `a0V` give `a0F`. A key never ends in `0`,
    /// so one always fits below any key.
    public static func between(_ lower: SortKey?, _ upper: SortKey?) -> SortKey {
        if let lower, let upper { precondition(lower < upper, "between needs lower < upper") }
        return SortKey(digits: midpoint(lower?.values[...] ?? [], upper?.values[...]))
    }

    private static func midpoint(_ a: ArraySlice<Int>, _ b: ArraySlice<Int>?) -> [Int] {
        if let b {
            var common = 0
            while common < b.count, (common < a.count ? a[a.startIndex + common] : 0) == b[b.startIndex + common] { common += 1 }
            if common > 0 { return Array(b.prefix(common)) + midpoint(a.dropFirst(common), b.dropFirst(common)) }
        }
        let low = a.first ?? 0
        let high = b?.first ?? base
        if high - low > 1 { return [(low + high) / 2] }
        if let b, b.count > 1 { return [b[b.startIndex]] }
        return [low] + midpoint(a.dropFirst(), nil)
    }

    /// `count` increasing keys strictly between `lower` and `upper`.
    public static func spread(_ count: Int, between lower: SortKey?, and upper: SortKey?) -> [SortKey] {
        guard count > 0 else { return [] }
        let key = between(lower, upper)
        let before = (count - 1) / 2
        return spread(before, between: lower, and: key) + [key] + spread(count - 1 - before, between: key, and: upper)
    }

    // MARK: - New keys

    /// Where the random digits of a new key come from. Two Hosts that put a card in the same gap at the same moment
    /// get different keys, so the cards do not tie.
    public struct DigitSource {
        /// A digit's value, 0 to 61.
        public var next: () -> Int

        public init(_ next: @escaping () -> Int) { self.next = next }

        public static let system = DigitSource { Int.random(in: 0..<SortKey.base) }
    }

    /// A key strictly between `lower` and `upper` that is not a prefix of `upper`, so any digits after it still sort
    /// below `upper`.
    private static func roomy(_ lower: SortKey?, _ upper: SortKey?) -> SortKey {
        var key = between(lower, upper)
        while let upper, upper.rawValue.hasPrefix(key.rawValue) { key = between(lower, key) }
        return key
    }

    /// Where a single new key goes in its gap. A card that goes directly after a card (last above the Bench line, last
    /// among the Pinned) or directly before one (first below the line) is the common path, and the middle would halve
    /// the gap each time; the neighbor's next step keeps the gap (ADR 0138).
    public enum Packing: Sendable {
        /// The middle of the gap: a move between two cards that the user picked.
        case middle
        /// The next count above the lower key, which keeps room above it.
        case againstLower
        /// The next count below the upper key, which keeps room below it.
        case againstUpper
    }

    /// `count` increasing keys strictly between `lower` and `upper`, each ending in 2 random digits, the last one not `0`.
    /// A key that `between` would give as a prefix of `upper` is replaced, so no new key lacks its random digits. One key
    /// with a `packing` other than `middle` hugs the neighbor that the packing names, when a key of that kind fits.
    public static func newKeys(_ count: Int, between lower: SortKey?, and upper: SortKey?, _ source: DigitSource,
                               packing: Packing = .middle) -> [SortKey] {
        guard count > 0 else { return [] }
        let room = count == 1 ? packed(packing, lower, upper) : nil
        let key = SortKey(digits: (room ?? roomy(lower, upper).values) + [source.next() % base, 1 + source.next() % (base - 1)])
        let before = (count - 1) / 2
        return newKeys(before, between: lower, and: key, source) + [key] + newKeys(count - 1 - before, between: key, and: upper, source)
    }

    /// The digits that random digits go after, when `packing` finds a place that fits; nil for the middle.
    private static func packed(_ packing: Packing, _ lower: SortKey?, _ upper: SortKey?) -> [Int]? {
        switch (packing, lower, upper) {
        case (.againstUpper, let lower, let upper?): return countingDown(from: upper.values, above: lower?.values)
        case (.againstLower, let lower?, _), (.againstUpper, let lower?, nil): return countingUp(from: lower.values, below: upper?.values)
        default: return nil
        }
    }

    /// A key's counter is the key without its 2 random digits. The next key adds 1 to the counter, as a number of the
    /// same width with a carry, so a width serves every key of its width before the key grows. When the width is used
    /// up, the key takes a counter under the neighbor's own digits, about twice as wide, and at most `widest` digits
    /// wider, so a long neighbor from many moves does not double (ADR 0138).
    private static func countingUp(from lower: [Int], below upper: [Int]?) -> [Int]? {
        if let next = incremented(Array(lower.dropLast(min(2, lower.count - 1)))), fits(next, below: upper) { return next }
        let wide = lower + [Int](repeating: 0, count: min(max(2, lower.count), widest) - 1) + [1]
        return fits(wide, below: upper) ? wide : nil
    }

    /// The mirror of `countingUp`: the counter loses 1, and a used-up width goes to a counter of `z` digits under the
    /// digits of the key before the neighbor's last one.
    private static func countingDown(from upper: [Int], above lower: [Int]?) -> [Int]? {
        if let next = decremented(Array(upper.dropLast(min(2, upper.count - 1)))), fits(next, above: lower) { return next }
        var wide = Array(upper.prefix(upper.count - 1)) + [upper[upper.count - 1] - 1]
        wide += [Int](repeating: base - 1, count: min(max(3, upper.count), widest))
        return fits(wide, above: lower) ? wide : nil
    }

    /// 8 more digits give 62^8 counts before the key grows again, more than any Board takes.
    private static let widest = 8

    private static func fits(_ key: [Int], below upper: [Int]?) -> Bool {
        guard let upper else { return true }
        return key.lexicographicallyPrecedes(upper) && !upper.starts(with: key)
    }

    private static func fits(_ key: [Int], above lower: [Int]?) -> Bool {
        lower.map { $0.lexicographicallyPrecedes(key) } ?? true
    }

    /// The number with 1 added, of the same width; nil when every digit is the highest.
    private static func incremented(_ digits: [Int]) -> [Int]? {
        var digits = digits
        for index in digits.indices.reversed() {
            if digits[index] < base - 1 { digits[index] += 1; return digits }
            digits[index] = 0
        }
        return nil
    }

    /// The number with 1 taken, of the same width; nil when every digit is 0.
    private static func decremented(_ digits: [Int]) -> [Int]? {
        var digits = digits
        for index in digits.indices.reversed() {
            if digits[index] > 0 { digits[index] -= 1; return digits }
            digits[index] = base - 1
        }
        return nil
    }

    /// The key that a card's own `sortKey` gives, else the key of its `order` number.
    public static func place(key: SortKey?, order: Double?) -> SortKey { key ?? SortKey(legacyOrder: order ?? 0) }

    // MARK: - The first key of a card

    /// The latest time that has a seed key: 2200-01-01.
    private static let farSeconds: Int64 = 7_258_118_400
    private static let secondsWidth = 6
    private static let legacyWidth = 11

    /// A fixed-width base-62 number, most significant digit first, with `middle` after it so the key does not end in `0`.
    private static func fixedWidth(_ value: UInt64, width: Int) -> SortKey {
        var digits = [Int](repeating: 0, count: width)
        var rest = value
        for index in stride(from: width - 1, through: 0, by: -1) {
            digits[index] = Int(rest % UInt64(base))
            rest /= UInt64(base)
        }
        return SortKey(digits: digits + [base / 2])
    }

    /// The first key of a card from its creation time, newest first: a later time gives a smaller key. The seconds count
    /// back from the year 2200 in 6 digits, so byte order is number order. A time outside 1970 to 2200 counts as the
    /// nearest end.
    public init(seconds: Int64) {
        self = Self.fixedWidth(UInt64(Self.farSeconds - min(max(seconds, 0), Self.farSeconds)), width: Self.secondsWidth)
    }

    /// The key of an order that an older Muxify wrote as a number, keeping the order of the numbers: the bits of the
    /// number, turned so that unsigned order is number order, as 11 base-62 digits (62^11 is more than 2^64). A number
    /// that is not finite counts as 0, as the sort of an older Muxify read it.
    public init(legacyOrder order: Double) {
        let number = order.isFinite ? order + 0 : 0
        let bits = number.bitPattern
        let sortable = bits >> 63 == 1 ? ~bits : bits | (1 << 63)
        self = Self.fixedWidth(sortable, width: Self.legacyWidth)
    }
}
