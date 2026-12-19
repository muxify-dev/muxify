import MuxifyCore

extension DropPlacement where ID == BoardDragID {
    /// Moves the dropped Topic or Board Session card `id` here: next to a card, or next to the Bench line where the line
    /// has no card on that side. Before the line is last above it, as Unbench does; after it is first on the Bench.
    /// While more than one Environment is shown, the card gets a key between its new neighbours of any Environment.
    @MainActor func move(_ id: BoardCardID, in store: WorkspaceStore) {
        if store.board.oneBoardCards != nil { return store.drop(.card(id), at: self) }
        switch self {
        case .before(.card(let anchor)): store.moveTopic(id, to: .before(anchor))
        case .after(.card(let anchor)): store.moveTopic(id, to: .after(anchor))
        case .before(.benchLine): store.dropNextToBenchLine(id, onBench: false)
        case .after(.benchLine): store.dropNextToBenchLine(id, onBench: true)
        case .before(.environmentCard), .after(.environmentCard): return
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
