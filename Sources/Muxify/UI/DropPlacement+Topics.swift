import MuxifyCore

extension DropPlacement where ID == BoardDragID {
    /// The placement of a dragged Topic or Board Session card next to another card, as the Topic order takes it. Nil next
    /// to the Bench line, which is no card: a card lands next to a card, also across the line.
    var topicPlacement: TopicPlacement? {
        switch self {
        case .before(.card(let id)): return .before(id)
        case .after(.card(let id)): return .after(id)
        case .before(.benchLine), .after(.benchLine): return nil
        }
    }
}

extension DropPlacement where ID == String {
    /// The placement of a dragged Session line, by Session ID, as a Topic's Session order takes it.
    var sessionPlacement: TopicSessionPlacement? {
        switch self {
        case .before(let id): return SessionID(rawValue: id).map(TopicSessionPlacement.before)
        case .after(let id): return SessionID(rawValue: id).map(TopicSessionPlacement.after)
        }
    }
}
