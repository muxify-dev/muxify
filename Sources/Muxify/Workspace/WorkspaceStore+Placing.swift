import MuxifyCore

// New Topic and New Worktree on the Target, which can be another machine than the Location's (ADR 0150).
extension WorkspaceStore {
    /// What a placing Action makes.
    enum Placed {
        case topic, worktree, session

        func failure(_ failure: TopicFailure) -> String {
            let what = switch self {
            case .topic: "Could not save the Topic."
            case .worktree: "Could not make the Worktree."
            case .session: "Could not start the Session."
            }
            let changed = failure.phase == .nothingChanged || failure.kind == .disconnected ? nil : failure.phase.summary
            return [what, changed, failure.message].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Every shown Environment as the palettes read it, in the Environment menu's order.
    var paletteMachines: [PaletteMachine] {
        let own = (rank: environmentRank(activeEnvironment), machine: PaletteMachine(self))
        let others = shownEnvironments.map { (rank: environmentRank($0.environment), machine: PaletteMachine($0)) }
        return ([own] + others).sorted { $0.rank < $1.rank }.map(\.machine)
    }

    /// Whether a shown Environment serves `feature`, so that a placing Action can start.
    func canPlace(_ feature: EnvironmentFeatures) -> Bool {
        link.features.contains(feature) || shownEnvironments.contains { $0.features.contains(feature) }
    }

    /// Makes a thing on the machine `name` and goes to it there. The request runs before the visit, so one that fails
    /// leaves the App Window where it is and says why in the step.
    func place(_ command: EnvironmentCommand, as placed: Placed, on name: String) {
        guard !palette.isPlacing, !changingTopic else { return }
        palette.placingFailure = nil
        let request = EnvironmentRequest(command)
        guard let shown = shownEnvironments.first(where: { $0.name == name }) else {
            guard name == environmentName else { return }
            if placed == .worktree, let worktreesRefusal { palette.placingFailure = worktreesRefusal; return }
            perform(request, presenting: .placed(placed))
            return
        }
        let invocation = palette.invocation
        palette.placingInvocation = invocation
        Task { [weak self] in
            let response = await self?.answer(to: request, on: shown)
            guard let self else { return }
            // The user closed the step while the request ran: the thing is made, and the App Window stays.
            let waits = self.palette.invocation == invocation
            switch response {
            case .changed(let change)?:
                guard waits else { return }
                if let id = change.topicID { await shown.lists(topic: id) }
                guard self.palette.invocation == invocation else { return }
                self.palette.placingInvocation = nil
                self.arrive(at: change, on: shown)
            case .failed(let failure)? where waits:
                self.palette.placingInvocation = nil
                self.palette.placingFailure = placed.failure(failure)
            case .failed(let failure)?: self.showFailedTopicRequest(failure)
            default: self.palette.placingInvocation = nil
            }
        }
    }

    /// ↩ on a Go to… row of another shown Environment: the App Window visits it there. A folder first starts its
    /// Session, and a machine that can start none keeps the palette open, whose note says why.
    func go(to ref: PaletteItem.Ref, on name: String) {
        guard let shown = shownEnvironments.first(where: { $0.name == name }) else { return }
        let arrival: Arrival
        switch ref {
        case .topic(let id, _): arrival = .card(.topic(id))
        case .boardSession(let id): arrival = .card(.session(id))
        case .session(let session): arrival = .session(session.id)
        case .sessionPath(let target):
            guard PaletteMachine(shown).startRefusal == nil else { return }
            return place(.newSession(sessionPath: target.directory.path, name: target.name), as: .session, on: name)
        case .window, .agent, .choice, .command: return
        }
        palette.close()
        visit(shown, arrivingAt: arrival)
    }

    /// The Location goes to what the request made. A new Topic has no Session, so Add a Session opens for it.
    private func arrive(at change: TopicChange, on shown: ShownEnvironment) {
        if let session = change.session {
            visit(shown, arrivingAt: .session(session.rawValue))
        } else if let topic = change.topicID {
            visit(shown, arrivingAt: .card(.topic(topic)))
            if environmentName == shown.name { presentAddSession(toTopic: topic) }
        }
        // No visit started, as during a reconnect. The thing is made, so ↩ in the step must not make it again.
        if environmentName != shown.name { palette.close() }
    }
}
