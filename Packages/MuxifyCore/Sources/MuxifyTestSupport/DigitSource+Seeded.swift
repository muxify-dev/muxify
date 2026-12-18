import MuxifyCore

extension SortKey.DigitSource {
    /// The same digits for the same seed, so a test gets the same keys on every run.
    public static func seeded(_ seed: UInt64) -> SortKey.DigitSource {
        var state = seed
        return SortKey.DigitSource {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % 62)
        }
    }
}
