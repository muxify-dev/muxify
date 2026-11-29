import Foundation

// The records lane: commands that need no plan. Each writes keys of Topic records and Board Sessions, Agent options in
// tmux, or both.
extension EnvironmentService {
    func changeRecords(_ request: EnvironmentRequest, client: String?) -> EnvironmentResponse {
        switch request.command {
        case .tags(let change): return changeTags(request, change, client: client)
        case .note(let note): return setNote(request, note, client: client)
        case .pin: return pin(request, true, client: client)
        case .unpin: return pin(request, false, client: client)
        case .moveCard(let move): return moveCard(request, move, client: client)
        case .moveBenchLine(let move): return moveBenchLine(move)
        case .chooseUnbenched(let cards): return chooseUnbenched(cards)
        case .replaceFromBench(let benched): return replaceFromBench(request, with: benched, client: client)
        case .unbenchTopic: return unbench(request, client: client)
        case .benchTopic: return bench(request, client: client)
        // The mapping for a client that did not declare `bench-line` (ADR 0106), which protocol 3 removes with the
        // `in_play` form of the snapshot (`EnvironmentSnapshot.inPlayForm`).
        case .chooseInPlay(let cards): return chooseUnbenched(cards)
        case .makeGuest: return unbench(request, client: client)
        case .fillOpenPlace(let place):
            return .failed(TopicFailure(kind: .placeNotOpen, phase: .nothingChanged,
                                        message: "In Play place \(place) is not an Open Place: the Board has no Open Places."))
        case .markRead(let change, let scope): return markRead(request, change, scope: scope, client: client)
        case .markAllRead: return markRead(request, .read, scope: nil, client: client)
        default: preconditionFailure("\(request.command) is not in the records lane")
        }
    }

    /// Pin and Unpin of the target's card, an open Topic or a Board Session, live or Dormant. A card that already has
    /// that Pin does not change.
    private func pin(_ request: EnvironmentRequest, _ pinned: Bool, client: String?) -> EnvironmentResponse {
        cardChange(request, client: client) { card in
            card.pinned == pinned ? nil : { try $0.pin(card.id, pinned) }
        }
    }

    /// A card move writes the order of the Board. Up on a No Topic Session that has no card makes it a Board Session.
    func moveCard(_ request: EnvironmentRequest, _ move: CardMove, client: String?) -> EnvironmentResponse {
        var phase = TopicFailure.Phase.nothingChanged
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let stepping = move == .up || move == .down
            let card = try self.card(request.target, caller: request.caller, contents: contents, snapshot: snapshot,
                                     client: client, allowSessionWithoutCard: stepping)
            let change: (inout TopicTransaction) throws -> Void
            switch move {
            case .up, .down:
                let cards = TopicCards.order(records: contents.records, boardSessions: contents.boardSessions,
                                             benchLine: contents.benchLine)
                let step: TopicCards.Step = move == .up ? .up : .down
                var outcome = TopicCards.step(card.id, step, in: cards)
                // The No Topic Session has no card, which `card` let through for this step.
                if outcome == .hidden, card.withoutCard != nil { outcome = TopicCards.stepSessionWithoutCard(step) }
                switch outcome {
                case .atEnd: throw TopicRequestError.cardAtEnd(card: card.label, up: move == .up, pinned: card.pinned)
                case .hidden:
                    if let window = card.withoutCard { throw TopicRequestError.cardHidden(Self.unbenchFirst(window)) }
                    throw TopicRequestError.cardHidden("\(card.label) has no card on the Board.")
                case .addToBoard:
                    guard let window = card.withoutCard else { return .changed(card.change) }
                    try addToBoard(window, snapshot: snapshot, client: client, phase: &phase)
                    return .changed(card.change)
                case .reorder, .unbench:
                    change = { try $0.apply(outcome, to: card.id) }
                }
            case .before(let ref):
                let anchor = try listID(ref, contents: contents, snapshot: snapshot)
                change = { try $0.move(card.id, to: .before(anchor)) }
            case .after(let ref):
                let anchor = try listID(ref, contents: contents, snapshot: snapshot)
                change = { try $0.move(card.id, to: .after(anchor)) }
            case .trade(let ref):
                let other = try listID(ref, contents: contents, snapshot: snapshot)
                change = { try $0.trade(card.id, with: other) }
            }
            try store.write(change)
            return .changed(card.change)
        } catch {
            return .failed(failure(error, phase: phase))
        }
    }

    /// Choose Unbenched writes the order of the Board, as a card move does.
    private func chooseUnbenched(_ cards: [BoardCardRef]) -> EnvironmentResponse {
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let chosen = try cards.map { try listID($0, contents: contents, snapshot: snapshot) }
            try store.write { try $0.chooseUnbenched(chosen) }
            return .changed(TopicChange(topicID: nil))
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// Raise, Lower or drop the Bench line: one write of the Board, with no target. A Board Session that goes below the line
    /// leaves the Board.
    private func moveBenchLine(_ move: BenchLineMove) -> EnvironmentResponse {
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let anchor: BoardCardID? = if case .after(let ref) = move { try listID(ref, contents: contents, snapshot: snapshot) } else { nil }
            try store.write { transaction in
                switch move {
                case .up: transaction.raiseBenchLine()
                case .down: transaction.lowerBenchLine()
                case .after: try transaction.moveBenchLine(after: anchor!)
                case .top: try transaction.moveBenchLine(after: nil)
                }
            }
            return .changed(TopicChange(topicID: nil))
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// Replace from Bench writes the order of the Board, as a card move does.
    private func replaceFromBench(_ request: EnvironmentRequest, with ref: BoardCardRef, client: String?) -> EnvironmentResponse {
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let card = try self.card(request.target, caller: request.caller, contents: contents, snapshot: snapshot, client: client)
            let benched = try listID(ref, contents: contents, snapshot: snapshot)
            try store.write { try $0.replaceFromBench(card.id, with: benched) }
            return .changed(benched.change(in: contents, snapshot: snapshot))
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// Unbench writes the order of the Board: the card below the Bench line goes last above it. A No Topic Session that
    /// has no card becomes a Board Session directly above the line. A card that is above the line does not change.
    private func unbench(_ request: EnvironmentRequest, client: String?) -> EnvironmentResponse {
        var phase = TopicFailure.Phase.nothingChanged
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let card = try self.card(request.target, caller: request.caller, contents: contents, snapshot: snapshot, client: client,
                                     allowSessionWithoutCard: true)
            let cards = TopicCards.order(records: contents.records, boardSessions: contents.boardSessions,
                                         benchLine: contents.benchLine)
            if let window = card.withoutCard {
                try addToBoard(window, snapshot: snapshot, client: client, phase: &phase)
            } else if TopicOrder.cut(cards).below.contains(where: { $0.id == card.id }) {
                try store.write { try $0.unbench(card.id) }
            }
            return .changed(card.change)
        } catch {
            return .failed(failure(error, phase: phase))
        }
    }

    /// Adds the No Topic Session of `window` to the Board: the Session gets its new Board Session's id in
    /// `@muxify_session_id` first, so a live Session never shows its own card as Dormant, then the Board Session goes
    /// directly above the Bench line.
    private func addToBoard(_ window: TmuxWindow, snapshot: TmuxSnapshot, client: String?, phase: inout TopicFailure.Phase) throws {
        let boardSession = BoardSession(session: window, order: .nan, isGuest: true, snapshot: snapshot)
        try executor.run([.tmux(["set-option", "-t", window.sessionID, "@muxify_session_id", boardSession.id])], client: client)
        phase = .changesStarted
        try store.write { $0.addToBoard(boardSession) }
    }

    /// Bench writes the order of the Board: the card goes first below the Bench line. Bench of a Board Session, live
    /// or Dormant, takes its card off the Board, and a No Topic Session that has no card does not change.
    private func bench(_ request: EnvironmentRequest, client: String?) -> EnvironmentResponse {
        cardChange(request, client: client, allowSessionWithoutCard: true) { card in
            card.withoutCard != nil ? nil : { try $0.bench(card.id) }
        }
    }

    /// A change of the target's card: one write of the Board. `change` gives nil when the card is already as the
    /// request asks.
    private func cardChange(_ request: EnvironmentRequest, client: String?, allowSessionWithoutCard: Bool = false,
                            _ change: (RequestCard) -> ((inout TopicTransaction) throws -> Void)?) -> EnvironmentResponse {
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let card = try self.card(request.target, caller: request.caller, contents: contents, snapshot: snapshot, client: client,
                                     allowSessionWithoutCard: allowSessionWithoutCard)
            guard let write = change(card) else { return .changed(card.change) }
            try store.write(write)
            return .changed(card.change)
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// One write of the Topic Unread keys, then one tmux option for each Agent. A nil `scope` is the whole Environment.
    private func markRead(_ request: EnvironmentRequest, _ change: ReadChange, scope: ReadScope?, client: String?) -> EnvironmentResponse {
        var phase = TopicFailure.Phase.nothingChanged
        do {
            let records = try store.read().records
            let snapshot = try serverSnapshot()
            let place = try scope.map { try readPlace($0, request, records: records, snapshot: snapshot, client: client) } ?? .environment
            let agents = scope == .topicMark ? [] : Agent.list(panes: snapshot.panes, windows: snapshot.windows, ordered: false)
            var changed = ReadPlan.changes(change, in: place, records: records, agents: agents, windows: snapshot.windows)
            if !changed.topicIDs.isEmpty {
                let ids = changed.topicIDs, unread = change == .unread
                let written = try store.write { transaction -> Set<String> in
                    var written: Set<String> = []
                    for record in transaction.records where ids.contains(record.id) && record.isUnread != unread {
                        try transaction.update(record.id) { $0.isUnread = unread }
                        written.insert(record.id)
                    }
                    return written
                }
                changed.topicIDs = ids.filter(written.contains)
                phase = .recordSaved
            }
            if !changed.paneIDs.isEmpty {
                if phase == .nothingChanged { phase = .changesStarted }
                try executor.run(changed.paneIDs.map { .tmux(AgentUnread.command(change == .unread, paneID: $0.rawValue)) }, client: client)
            }
            return .readChanged(changed)
        } catch {
            return .failed(failure(error, phase: phase))
        }
    }

    /// The place of `scope` that holds the target: the target itself when it is that kind, else the place of its Pane.
    /// A Settled Topic keeps its Unread mark in the Settled list, so a Topic named by ref is read whether it is open or not.
    private func readPlace(_ scope: ReadScope, _ request: EnvironmentRequest, records: [TopicRecord], snapshot: TmuxSnapshot,
                           client: String?) throws -> ReadPlan.Place {
        switch (scope, request.target) {
        case (.topic, .topic(let ref)?), (.topicMark, .topic(let ref)?):
            return .topic(try ref.resolve(in: records, open: false).id)
        case (.topic, _), (.topicMark, _):
            return .topic(try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client).id)
        case (.session, _):
            return .session(try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client).sessionID)
        case (.window, _), (.pane, _):
            guard let pane = paneRequest(request.target, caller: request.caller) else { throw TopicRequestError.noTarget }
            let source = try executor.pane(pane, in: snapshot, client: client).source
            return scope == .window ? .window(source.window.id) : .pane(source.paneID)
        }
    }

    /// A card on the wire as the Board names it. A live Board Session named by its tmux id is that card; a Session that
    /// has no card names none, and the change that takes it fails as for a card that is gone.
    private func listID(_ ref: BoardCardRef, contents: TopicContents, snapshot: TmuxSnapshot) throws -> BoardCardID {
        switch ref {
        case .topic(let topic): return .topic(try topic.resolve(in: contents.records).id)
        case .liveSession(let session): return .session(liveBoardSession(of: session.rawValue, contents: contents, snapshot: snapshot)?.id ?? session.rawValue)
        case .boardSession(let id): return .session(id)
        // The Board has no Open Place, so a ref to one names no card.
        case .openPlace: throw TopicOrder.Failure.sourceUnavailable
        }
    }

    private static func unbenchFirst(_ session: TmuxWindow) -> String {
        "The Session \(session.sessionName) has no card on the Board. Add it to the Board first: muxify topic unbench --session \(session.sessionID)."
    }

    /// The card that a request acts on. `withoutCard` is set when the target is a No Topic Session that has no card and
    /// the request may give it one: `id` is the id that its Board Session would get.
    struct RequestCard {
        let id: BoardCardID
        let label: String
        let pinned: Bool
        /// A Board Session's live Session, if any.
        let session: String?
        let withoutCard: TmuxWindow?

        /// What a request that changed this card changed: its Topic, or its Board Session.
        var change: TopicChange {
            if case .topic(let id) = self.id { return TopicChange(topicID: id) }
            return TopicChange(topicID: nil, session: session.flatMap(SessionID.init(rawValue:)))
        }
    }

    /// The card that a request moves: the target's open Topic, else the target's Board Session, live or Dormant. With
    /// `allowSessionWithoutCard`, a No Topic Session that has no card answers as the card its Board Session would be,
    /// for the change that makes it one.
    private func card(_ target: EnvironmentTarget?, caller: TopicCaller?, contents: TopicContents, snapshot: TmuxSnapshot,
                      client: String?, allowSessionWithoutCard: Bool = false) throws -> RequestCard {
        let records = contents.records
        if case .topic(let ref)? = target {
            let topic = try ref.resolve(in: records)
            return RequestCard(id: .topic(topic.id), label: "The Topic " + TopicLabels(records).label(of: topic), pinned: topic.isPinned,
                               session: nil, withoutCard: nil)
        }
        if case .boardSession(let id)? = target {
            let boardSession = try boardSessionRow(id, in: contents)
            let live = boardSession.windows(in: snapshot.windows, open: records.openTopicIDs).first
            return RequestCard(id: .session(id), label: "The Board Session " + (live?.sessionName ?? boardSession.name),
                               pinned: boardSession.isPinned,
                               session: live?.sessionID, withoutCard: nil)
        }
        let window = try sessionWindow(target, caller: caller, snapshot: snapshot, client: client)
        if let topic = records.first(where: { $0.id == window.topicID && $0.settledAt == nil }) {
            return RequestCard(id: .topic(topic.id), label: "The Topic " + TopicLabels(records).label(of: topic), pinned: topic.isPinned,
                               session: nil, withoutCard: nil)
        }
        guard let boardSession = liveBoardSession(of: window.sessionID, contents: contents, snapshot: snapshot) else {
            guard allowSessionWithoutCard else { throw TopicRequestError.cardHidden(Self.unbenchFirst(window)) }
            return RequestCard(id: .session(window.sessionRecordID), label: "The Session " + window.sessionName, pinned: false,
                               session: window.sessionID, withoutCard: window)
        }
        return RequestCard(id: .session(boardSession.id), label: "The Board Session " + window.sessionName, pinned: boardSession.isPinned,
                           session: window.sessionID, withoutCard: nil)
    }

    /// The Board Session of the live Session `session`, when that Session has a card on the Board.
    private func liveBoardSession(of session: String, contents: TopicContents, snapshot: TmuxSnapshot) -> BoardSession? {
        contents.boardSessions.bySession(in: snapshot.windows, open: contents.records.openTopicIDs)[session]
    }

    /// Tags are one column of one record, so a Tag change writes only that column.
    private func changeTags(_ request: EnvironmentRequest, _ change: TopicTagChange, client: String?) -> EnvironmentResponse {
        do {
            let records = try store.read().records
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: try serverSnapshot(), client: client)
            try checkDefined(change, on: topic.tags)
            try store.write { try $0.changeTags(of: topic.id, change) }
            return .changed(TopicChange(topicID: topic.id))
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// The Topic Note is one key of one record, as Tags are.
    private func setNote(_ request: EnvironmentRequest, _ note: String?, client: String?) -> EnvironmentResponse {
        do {
            let records = try store.read().records
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: try serverSnapshot(), client: client)
            try store.write { try $0.setNote(of: topic.id, note) }
            return .changed(TopicChange(topicID: topic.id))
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// Only the Tags in `topics.tags` can be added; a Tag the Config no longer defines can stay on its Topic.
    func checkDefined(_ change: TopicTagChange, on tags: Set<Tag>) throws {
        let undefined = topics.tags?.undefinedTags(added: change, to: tags) ?? change.applied(to: tags).subtracting(tags).sorted()
        guard undefined.isEmpty else { throw TopicRequestError.undefinedTags(undefined) }
    }
}

private extension BoardCardID {
    /// What a request that moved this card changed: its Topic, or its Board Session's live Session.
    func change(in contents: TopicContents, snapshot: TmuxSnapshot) -> TopicChange {
        switch self {
        case .topic(let id): return TopicChange(topicID: id)
        case .session(let id):
            let session = contents.boardSessions.first { $0.id == id }?.windows(in: snapshot.windows, open: contents.records.openTopicIDs).first
            return TopicChange(topicID: nil, session: session.flatMap { SessionID(rawValue: $0.sessionID) })
        case .benchLine: return TopicChange(topicID: nil)
        }
    }
}
