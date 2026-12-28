import PaneCore

/// A guarded split or New Window keeps its Session and Op across a break.
/// Only a server that can refuse a late copy may receive the same Op twice.
public enum SplitLane: LaneRule {
    public static let afterBreak = BreakRule.askFirst

    public static let limit: Duration = .seconds(30)

    public enum Verb: String, Sendable { case right, down, left, up, newWindow }

    public struct Sent: Equatable, Sendable {
        public let op: Int
        public let verb: Verb
        public let session: String
        public let guarded: Bool
        public let serverPID: Int?
        public let tappedAt: Duration

        public init(op: Int, verb: Verb, session: String, guarded: Bool, serverPID: Int?,
                    tappedAt: Duration = .zero) {
            self.op = op
            self.verb = verb
            self.session = session
            self.guarded = guarded
            self.serverPID = serverPID
            self.tappedAt = tappedAt
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle, waiting(Sent), verifying(Sent)
        case sending(Sent, again: Bool, doubt: Bool), kept(Sent), checking(Sent)
    }

    public struct State: Equatable, Sendable {
        public let nextOp: Int
        public let phase: Phase

        public init(nextOp: Int = 1, phase: Phase = .idle) {
            self.nextOp = nextOp
            self.phase = phase
        }
    }

    public enum Answer: Sendable {
        case read(held: Int, serverPID: Int, error: String?, made: String?, active: String?)
        case gone, failed(String)
    }

    public enum Event: Sendable {
        /// A queued tap keeps its original time when it reaches the front of the queue.
        case tapped(Verb, session: String, guarded: Bool, serverPID: Int?,
                    connected: Bool = true, tappedAt: Duration? = nil)
        case expired(op: Int)
        case answered(Answer), deadline(op: Int)
    }

    public enum Outcome: Equatable, Sendable {
        case made(String), waits, refused(String), dropped(String)
    }

    public enum Effect: Equatable, Sendable {
        case send(Sent), read(Sent), settled(op: Int, outcome: Outcome), doubt(op: Int)
    }

    public static func step(_ state: State, _ event: LaneEvent<Event>, at now: Duration = .zero)
        -> (state: State, effects: [Effect]) {
        func move(_ phase: Phase, _ effects: Effect...) -> (State, [Effect]) {
            (State(nextOp: state.nextOp, phase: phase), effects)
        }
        func end(_ sent: Sent, _ outcome: Outcome) -> (State, [Effect]) {
            move(.idle, .settled(op: sent.op, outcome: outcome))
        }
        func ran(_ sent: Sent, _ made: String?, _ active: String?) -> (State, [Effect]) {
            if let pane = made ?? (sent.guarded ? nil : active) { return end(sent, .made(pane)) }
            return end(sent, .dropped("tmux ran it but did not say which Pane it made"))
        }

        func expire(_ sent: Sent) -> (State, [Effect]) {
            let outcome = Outcome.dropped("tmux did not run it within 30 s")
            return (State(nextOp: sent.op + 1), [.settled(op: sent.op, outcome: outcome)])
        }
        func start(_ sent: Sent, connected: Bool, again: Bool) -> (State, [Effect]) {
            guard now - sent.tappedAt < limit else { return expire(sent) }
            let phase: Phase = connected ? .sending(sent, again: again, doubt: false) : .waiting(sent)
            return (State(nextOp: sent.op + 1, phase: phase), connected ? [.send(sent)] : [])
        }
        func checked(_ sent: Sent, _ answer: Answer, again: Bool) -> (State, [Effect]) {
            if !again && now - sent.tappedAt >= limit { return expire(sent) }
            switch answer {
            case .read(let held, let pid, _, let made, let active):
                guard pid == sent.serverPID else { return end(sent, .dropped("the tmux server started again")) }
                if held >= sent.op {
                    if !again { return end(sent, .dropped("the Session already has this Op")) }
                    return ran(sent, made, active)
                }
                return start(sent, connected: true, again: again)
            case .gone: return end(sent, .dropped("the Session is gone"))
            case .failed(let error): return end(sent, .dropped("the Session's Op did not read: \(error)"))
            }
        }

        switch (state.phase, event) {
        case (.idle, .input(.tapped(let verb, let session, let guarded, let pid, let connected, let tappedAt))):
            let sent = Sent(op: state.nextOp, verb: verb, session: session, guarded: guarded, serverPID: pid,
                            tappedAt: tappedAt ?? now)
            return start(sent, connected: connected, again: false)
        case (.waiting(let sent), .connected):
            guard now - sent.tappedAt < limit else { return expire(sent) }
            return move(.verifying(sent), .read(sent))
        case (.verifying(let sent), .lost):
            guard now - sent.tappedAt < limit else { return expire(sent) }
            return move(.waiting(sent))
        case (.waiting(let sent), .input(.expired(let op))), (.verifying(let sent), .input(.expired(let op))):
            guard sent.op == op && now - sent.tappedAt >= limit else { return (state, []) }
            return expire(sent)
        case (.sending(let sent, _, _), .lost):
            guard sent.guarded else {
                return end(sent, .dropped("tmux is older than 3.2 and cannot refuse a copy, so it is not sent again"))
            }
            return move(.kept(sent), .settled(op: sent.op, outcome: .waits))
        case (.kept(let sent), .connected):
            return move(.checking(sent), .read(sent))
        case (.checking(let sent), .lost):
            return move(.kept(sent))
        case (.sending(let sent, let again, false), .input(.deadline(let op))) where sent.op == op:
            return move(.sending(sent, again: again, doubt: true), .doubt(op: op), .settled(op: op, outcome: .waits))
        case (.sending(let sent, _, _), .input(.answered(let answer))):
            switch answer {
            case .read(let held, _, let error, let made, let active):
                if held >= sent.op { return ran(sent, made, active) }
                return end(sent, .refused(error ?? "tmux did not run it"))
            case .gone: return end(sent, .refused("the Session is gone"))
            case .failed(let error): return end(sent, .refused(error))
            }
        case (.verifying(let sent), .input(.answered(let answer))):
            return checked(sent, answer, again: false)
        case (.checking(let sent), .input(.answered(let answer))):
            return checked(sent, answer, again: true)
        default: return (state, [])
        }
    }
}
