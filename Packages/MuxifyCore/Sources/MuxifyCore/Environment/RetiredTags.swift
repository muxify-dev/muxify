import Foundation

/// The `tags` key of a wire type, kept for a peer that still reads it. Tags are gone (ADR 0132), but a message key is
/// never removed within a protocol (ADR 0086), so every message that had `tags` still carries it, always `[]`. What
/// a peer sends there is ignored, and a message without the key decodes.
public struct RetiredTags: Codable, Hashable, Sendable {
    public init() {}

    public init(from decoder: Decoder) throws {}

    public func encode(to encoder: Encoder) throws {
        _ = encoder.unkeyedContainer()
    }
}

extension KeyedDecodingContainer {
    public func decode(_ type: RetiredTags.Type, forKey key: Key) throws -> RetiredTags { RetiredTags() }
}
