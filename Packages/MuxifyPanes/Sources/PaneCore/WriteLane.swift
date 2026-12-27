/// The caller keeps the request, its id and the original answer or error.
/// A retry sends that same request. A link event alone cannot tell whether its channel ended.
public enum WriteLane: LaneRule {
    public static let afterBreak = BreakRule.sendAgain

    public enum Attempt: Int, Sendable { case first = 1, second }
    public enum Doubt: String, Sendable { case deadline, channelEnded, failure }
    public enum End: Equatable, Sendable { case answered, thrown, inDoubt(Doubt) }
    public enum State: Equatable, Sendable { case sending(Attempt), ended(End) }
    public enum Event: Sendable { case answered, failed, channelEnded, deadline }
    public enum Effect: Equatable, Sendable { case send(Attempt), settled(End) }

    public static func step(_ state: State, _ event: LaneEvent<Event>, at now: Duration = .zero)
        -> (state: State, effects: [Effect]) {
        func settle(_ end: End) -> (State, [Effect]) { (.ended(end), [.settled(end)]) }

        guard case .input(let input) = event else { return (state, []) }
        switch state {
        case .ended(.inDoubt):
            switch input {
            case .answered: return settle(.answered)
            case .failed: return settle(.thrown)
            case .deadline, .channelEnded: return (state, [])
            }
        case .ended: return (state, [])
        case .sending(let attempt):
            switch input {
            case .answered: return settle(.answered)
            case .deadline: return settle(.inDoubt(.deadline))
            case .failed: return settle(attempt == .first ? .thrown : .inDoubt(.failure))
            case .channelEnded:
                if attempt == .second { return settle(.inDoubt(.channelEnded)) }
                return (.sending(.second), [.send(.second)])
            }
        }
    }
}
