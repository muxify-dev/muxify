import PaneCore

/// A guarded split or New Window keeps its Session and Op across a break.
/// Only a server that can refuse a late copy may receive the same Op twice.
public enum SplitLane: LaneRule {
    public static let afterBreak = BreakRule.askFirst

    public enum Verb: String, Sendable { case right, down, left, up, newWindow }

    public struct Sent: Equatable, Sendable {
        public let op: Int
        public let verb: Verb
        public let session: String
        public let guarded: Bool
        public let serverPID: Int?

        public init(op: Int, verb: Verb, session: String, guarded: Bool, serverPID: Int?) {
            self.op = op
            self.verb = verb
            self.session = session
            self.guarded = guarded
            self.serverPID = serverPID
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle, sending(Sent, again: Bool, doubt: Bool), kept(Sent), checking(Sent)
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
        case tapped(Verb, session: String, guarded: Bool, serverPID: Int?)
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

        switch (state.phase, event) {
        case (.idle, .input(.tapped(let verb, let session, let guarded, let pid))):
            let sent = Sent(op: state.nextOp, verb: verb, session: session, guarded: guarded, serverPID: pid)
            return (State(nextOp: state.nextOp + 1, phase: .sending(sent, again: false, doubt: false)), [.send(sent)])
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
        case (.checking(let sent), .input(.answered(let answer))):
            switch answer {
            case .read(let held, let pid, _, let made, let active):
                guard pid == sent.serverPID else { return end(sent, .dropped("the tmux server started again")) }
                if held >= sent.op { return ran(sent, made, active) }
                return move(.sending(sent, again: true, doubt: false), .send(sent))
            case .gone: return end(sent, .dropped("the Session is gone"))
            case .failed(let error): return end(sent, .dropped("the Session's Op did not read: \(error)"))
            }
        default: return (state, [])
        }
    }
}
