import Foundation

/// A card's place in the Board's order: a non-empty string of the digits `0-9A-Za-z` that never ends in the lowest digit
/// `0`, compared by bytes (ADR 0151). The order is one scale that every Host shares, so no Host renumbers the cards of
/// another: a key between two keys always exists, and making it changes no other key. The string reads as a fraction in
/// base 62, `0.d1d2d3…`, and a key that never ends in `0` has exactly one spelling.
public struct SortKey: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
    static let base = digits.count
    private static let middle = digits[base / 2]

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

    /// A key above every key that a card gets: the Bench line of a reader that has none stored yet.
    public static let afterEveryKey = SortKey("zzzzzzzzzzzzzzzzzzzz")!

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

    // MARK: - Random digits

    /// Where the random digits of a new key come from. Two Hosts that place a card in the same gap at the same moment
    /// get different keys, so the cards do not tie.
    public struct DigitSource {
        /// A digit's value, 0 to 61.
        public var next: () -> Int

        public init(_ next: @escaping () -> Int) { self.next = next }

        public static let system = DigitSource { Int.random(in: 0..<SortKey.base) }

        /// The same digits for the same seed.
        public static func seeded(_ seed: UInt64) -> DigitSource {
            var state = seed
            return DigitSource {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 33) % UInt64(SortKey.base))
            }
        }
    }

    /// The key with 2 random digits after it, the last one not `0`. When that is not below `upper`, the key itself.
    public func withRandomDigits(_ source: DigitSource, below upper: SortKey?) -> SortKey {
        let extra = [source.next() % Self.base, 1 + source.next() % (Self.base - 1)]
        let result = SortKey(digits: values + extra)
        return upper.map { result < $0 } ?? true ? result : self
    }

    /// `count` increasing keys strictly between `lower` and `upper`, each with random digits.
    public static func newKeys(_ count: Int, between lower: SortKey?, and upper: SortKey?, _ source: DigitSource) -> [SortKey] {
        let plain = spread(count, between: lower, and: upper)
        return plain.indices.map { plain[$0].withRandomDigits(source, below: $0 + 1 < plain.count ? plain[$0 + 1] : upper) }
    }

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
