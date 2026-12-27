/// A switch can span two connections. It belongs to the view that presents their Panes.
public struct PaneSwitch: PaneMachine, Sendable {
    public enum Phase: Sendable { case initial, staging, revealed, live, cancelled }

    public enum Event: Sendable {
        case pick
        case deadline
        case progress(active: PaneID, drawn: Bool, allVisibleDrawn: Bool)
        case cancel
    }

    public enum Action: Equatable, Sendable {
        case dimOld, discardStaged
        case reveal
        case releaseInput(PaneID)
        case drawn
        case cancel
    }

    public private(set) var phase = Phase.initial
    public var waiting: Bool { phase == .initial || phase == .staging }
    public let limit: Duration

    public init(limit: Duration) {
        self.limit = limit
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch event {
        case .pick:
            let action: Action = phase == .staging ? .discardStaged : .dimOld
            phase = .staging
            return [action]
        case .deadline:
            guard waiting else { return [] }
            phase = .revealed
            return [.reveal]
        case .progress(let active, let drawn, let ready):
            guard phase != .cancelled, phase != .live else { return [] }
            var actions: [Action] = []
            if ready && waiting {
                phase = .revealed
                actions.append(.reveal)
            }
            if phase == .revealed && drawn {
                actions.append(.releaseInput(active))
                if ready {
                    phase = .live
                    actions.append(.drawn)
                }
            }
            return actions
        case .cancel:
            guard phase != .live, phase != .cancelled else { return [] }
            phase = .cancelled
            return [.cancel]
        }
    }
}

/// Only the first input starts the timeout. A later key cannot extend the wait for earlier keys.
public struct SwitchInput: Sendable {
    public enum Action: Equatable, Sendable {
        case ignore
        case hold
        case startExpiry(after: Duration)
    }

    public let limit: Duration

    public init(limit: Duration) {
        self.limit = limit
    }

    public func receive<Key>(_ input: PaneEntry<Key>, expiryPending: Bool) -> Action {
        guard input.switchCount != nil else { return .ignore }
        return expiryPending ? .hold : .startExpiry(after: limit)
    }

    public func canRelease(picked: WindowID?, showing: WindowID?, active: PaneID?, drawn: PaneID) -> Bool {
        (picked == nil || picked == showing) && active == drawn
    }
}
