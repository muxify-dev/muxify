/// A Say waits for its turn in one conversation. Once sent it has the same Request id rule as a Write.
public enum SayLane: LaneRule {
    public static let afterBreak = WriteLane.afterBreak
    public enum State: Equatable, Sendable { case queued, started(WriteLane.State) }
    public enum Event: Sendable { case turn, write(WriteLane.Event) }
    public typealias Effect = WriteLane.Effect

    public static func step(_ state: State, _ event: LaneEvent<Event>, at now: Duration = .zero)
        -> (state: State, effects: [Effect]) {
        switch (state, event) {
        case (.queued, .input(.turn)):
            return (.started(.sending(.first)), [.send(.first)])
        case (.started(let write), .input(.write(let input))):
            let result = WriteLane.step(write, .input(input), at: now)
            return (.started(result.state), result.effects)
        default: return (state, [])
        }
    }
}
