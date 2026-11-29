import Foundation
import MuxifyCore

/// What a reader of the `in_play` form takes from a `snapshot` item or an `environment_show` answer: the cards of each
/// part, by kind and id. The Host's old form only encodes (`LegacySnapshot`), so a test reads it with this.
struct OlderShownRead: Decodable, Equatable {
    enum Card: Equatable {
        case topic(String), session(String), dormant(String), openPlace(String)
    }

    var pinned: [Card]
    var limit: Int
    var places: [Card]
    var guests: [Card]
    var bench: [Card]
    var noTopic: [String]
    /// The whole item, so two items are equal only when every key is, the sessions and the Sidebar too.
    private var whole: JSONValue

    var cards: [Card] { pinned + places + guests + bench }

    private enum Keys: String, CodingKey { case pinned, unpinned, noTopic = "no_topic" }
    private enum UnpinnedKeys: String, CodingKey { case kind, limit, places, guests, bench }
    private enum CardKeys: String, CodingKey { case kind, id, topic, sessions }
    private struct TopicID: Decodable { var id: String }

    init(from decoder: Decoder) throws {
        whole = try JSONValue(from: decoder)
        let values = try decoder.container(keyedBy: Keys.self)
        pinned = try values.decode([CardRead].self, forKey: .pinned).map(\.card)
        noTopic = try values.decode([String].self, forKey: .noTopic)
        let unpinned = try values.nestedContainer(keyedBy: UnpinnedKeys.self, forKey: .unpinned)
        guard try unpinned.decode(String.self, forKey: .kind) == "in_play" else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: unpinned, debugDescription: "not the in_play form")
        }
        limit = try unpinned.decode(Int.self, forKey: .limit)
        places = try unpinned.decode([CardRead].self, forKey: .places).map(\.card)
        guests = try unpinned.decode([CardRead].self, forKey: .guests).map(\.card)
        bench = try unpinned.decode([CardRead].self, forKey: .bench).map(\.card)
    }

    private struct CardRead: Decodable {
        var card: Card

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CardKeys.self)
            switch try values.decode(String.self, forKey: .kind) {
            case "topic": card = .topic(try values.decode(TopicID.self, forKey: .topic).id)
            case "session": card = .session(try values.decode([String].self, forKey: .sessions)[0])
            case "dormant_session": card = .dormant(try values.decode(String.self, forKey: .id))
            case "open_place": card = .openPlace(try values.decode(String.self, forKey: .id))
            default: throw DecodingError.dataCorruptedError(forKey: .kind, in: values, debugDescription: "unknown card")
            }
        }
    }
}

/// An `environment_show` answer as a reader of the `in_play` form takes it.
struct OlderAnswer: Decodable {
    var snapshot: OlderShownRead
}
