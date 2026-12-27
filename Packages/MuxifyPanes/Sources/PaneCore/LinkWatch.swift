public struct DisconnectCause: Equatable, Sendable {
    public enum Kind: Sendable {
        case transportLost, hostUnreachable, authentication, hostKey, serverMissing, sessionEnded, userClosed, unknown
    }

    public let kind: Kind
    public let detail: String

    public init(_ kind: Kind, detail: String = "") {
        self.kind = kind
        self.detail = detail
    }

    public var retries: Bool {
        switch kind {
        case .transportLost, .hostUnreachable: true
        case .authentication, .hostKey, .serverMissing, .sessionEnded, .userClosed, .unknown: false
        }
    }
}

public enum LinkState: Equatable, Sendable {
    case up, suspect(retryAt: Duration), down(retryAt: Duration), refused(DisconnectCause)
}

/// Times are offsets from one origin chosen by the caller. A try can still be in progress when the notice is due.
public struct LinkWatch: Sendable {
    public static let askAfter = Duration.seconds(8)
    public static let reportAfter = Duration.seconds(16)
    public static func replaceAfter(failures: Int) -> Duration {
        .seconds(60 * (1 << min(max(failures, 0), 2)))
    }

    public static let grace = Duration.seconds(10)
    public static let delays: [Duration] = [0, 1, 2, 5, 10, 30].map { .seconds($0) }

    public enum Event: Sendable { case opened, closed(DisconnectCause), userActed, tryNow, wake }
    public enum Action: Equatable, Sendable { case shows(LinkState), connect, wake(at: Duration) }

    public private(set) var state = LinkState.up
    private var graceEnds: Duration?
    public private(set) var nextTry: Duration?
    private var delay = 0

    public init() {}

    /// Replace the previous timer with the returned wake, if any. Report the result of each connect once.
    public mutating func handle(_ event: Event, at now: Duration, luck: Double = 0.5) -> [Action] {
        let before = state
        switch event {
        case .opened:
            self = Self()
        case .closed(let cause):
            guard cause.retries else {
                self = Self()
                state = .refused(cause)
                break
            }
            if case .up = state { graceEnds = now + Self.grace }
            let last = Self.delays.count - 1
            let base = Self.delays[delay]
            let jitter = delay == last ? (base / 5) * (2 * min(1, max(0, luck)) - 1) : .zero
            let at = now + base + jitter
            delay = min(last, delay + 1)
            nextTry = at
            state = graceEnds == nil ? .down(retryAt: at) : .suspect(retryAt: at)
        case .tryNow:
            switch state {
            case .up: return []
            case .suspect, .down:
                if nextTry == nil { return graceEnds.map { [.wake(at: $0)] } ?? [] }
            case .refused: break
            }
            graceEnds = nil
            delay = 1
            nextTry = now
            state = .down(retryAt: now)
        case .userActed:
            if graceEnds != nil { graceEnds = now }
        case .wake: break
        }

        if let end = graceEnds, now >= end, case .suspect(let at) = state {
            graceEnds = nil
            state = .down(retryAt: at)
        }
        var actions: [Action] = state == before ? [] : [.shows(state)]
        if let at = nextTry, now >= at {
            nextTry = nil
            actions.append(.connect)
        }
        if let at = [nextTry, graceEnds].compactMap({ $0 }).min() { actions.append(.wake(at: at)) }
        return actions
    }
}
