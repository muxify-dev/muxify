import Foundation

/// Any JSON value. A remembered Session and its Windows are open JSON: a key that this Muxify does not know stays as
/// it is.
public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), integer(Int64), unsignedInteger(UInt64), number(Decimal), string(String)
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let item = try? value.decode(Bool.self) { self = .bool(item) }
        else if let item = try? value.decode(Int64.self) { self = .integer(item) }
        else if let item = try? value.decode(UInt64.self) { self = .unsignedInteger(item) }
        else if let item = try? value.decode(Decimal.self) { self = .number(item) }
        else if let item = try? value.decode(String.self) { self = .string(item) }
        else if let item = try? value.decode([JSONValue].self) { self = .array(item) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let item): try value.encode(item)
        case .integer(let item): try value.encode(item)
        case .unsignedInteger(let item): try value.encode(item)
        case .number(let item): try value.encode(item)
        case .string(let item): try value.encode(item)
        case .array(let item): try value.encode(item)
        case .object(let item): try value.encode(item)
        }
    }

    public var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var array: [JSONValue]? {
        if case .array(let values) = self { return values }
        return nil
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let values) = self { return values[key] }
        return nil
    }
}

public struct TopicRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String?
    public var slug: String?
    public var createdAt: String?
    public var settledAt: String?
    /// The card's place as an older Muxify and an older peer read it: the Host keeps it in step with `sortKey` whenever the
    /// order changes (`TopicTable.save`). The Board sorts by `sortKey`.
    public var order: Double?
    /// The card's place in the Board's order (ADR 0138). Nil for a record that came from a peer or a build that has only
    /// `order`: the sort reads `SortKey(legacyOrder:)` then. The `environment` events carry it only to a peer that declared
    /// `sort-keys` (ADR 0140); `encode(to:)` never writes it.
    public var sortKey: SortKey?
    public var sessions: [JSONValue] = []
    /// The user ordered the Sessions by hand, so `sessions` gives their order (`session_order: manual`).
    public var hasManualSessionOrder = false
    /// The Topic stays above every Topic that is not Pinned (`pinned: true`).
    public var isPinned = false
    public var isUnread = false
    /// The Topic Note: one line that tells the user what they were doing in the Topic. Nil is no Note.
    public var note: String?

    public init(id: String, title: String? = nil, slug: String? = nil) {
        self.id = id
        self.title = title
        self.slug = slug
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, slug, order, sessions
        case sortKey = "sort_key"
        case createdAt = "created_at", settledAt = "settled_at"
        case sessionOrder = "session_order", pinned, unread, note
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        guard Self.isValidID(id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "expected a Topic id that is a filename")
        }
        title = try values.decodeIfPresent(String.self, forKey: .title)
        slug = try values.decodeIfPresent(String.self, forKey: .slug)
        createdAt = try values.decodeIfPresent(String.self, forKey: .createdAt)
        settledAt = try values.decodeIfPresent(String.self, forKey: .settledAt)
        order = try values.decodeIfPresent(Double.self, forKey: .order)
        sortKey = (try? values.decodeIfPresent(SortKey.self, forKey: .sortKey)) ?? nil
        sessions = try values.decodeIfPresent([JSONValue].self, forKey: .sessions) ?? []
        hasManualSessionOrder = (try? values.decodeIfPresent(String.self, forKey: .sessionOrder)) == "manual"
        isPinned = (try? values.decodeIfPresent(Bool.self, forKey: .pinned)) == true
        isUnread = (try? values.decodeIfPresent(Bool.self, forKey: .unread)) == true
        note = try values.decodeIfPresent(String.self, forKey: .note)
    }

    /// A Topic id is a filename: not empty, not `.` or `..`, and without `/` or NUL.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\0")
    }

    public func encode(to encoder: Encoder) throws { try encode(to: encoder, withSortKey: false) }

    /// With `withSortKey`, the record also carries its key, as a peer that declared `sort-keys` reads it (ADR 0140).
    func encode(to encoder: Encoder, withSortKey: Bool) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        if withSortKey { try values.encodeIfPresent(sortKey, forKey: .sortKey) }
        try values.encodeIfPresent(title, forKey: .title)
        try values.encodeIfPresent(slug, forKey: .slug)
        try values.encodeIfPresent(createdAt, forKey: .createdAt)
        try values.encodeIfPresent(settledAt, forKey: .settledAt)
        try values.encodeIfPresent(order, forKey: .order)
        try values.encode(sessions, forKey: .sessions)
        if hasManualSessionOrder { try values.encode("manual", forKey: .sessionOrder) }
        if isUnread { try values.encode(true, forKey: .unread) }
        if isPinned { try values.encode(true, forKey: .pinned) }
        try values.encodeIfPresent(note, forKey: .note)
    }
}

extension TopicRecord {
    /// The record as an older Muxify has it: with no key, so the sort reads its `order`.
    var withoutSortKey: TopicRecord {
        var record = self
        record.sortKey = nil
        return record
    }
}
