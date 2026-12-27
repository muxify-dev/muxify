public enum BreakRule: Sendable { case askFirst, sendAgain, holdForYou }

public enum LaneEvent<Event: Sendable>: Sendable {
    case lost, connected, input(Event)
}

/// The Outbox runs the effects for one target in order. A rule never opens a Connection.
public protocol LaneRule {
    associatedtype State: Sendable
    associatedtype Event: Sendable
    associatedtype Effect: Sendable
    static var afterBreak: BreakRule { get }
    static func step(_ state: State, _ event: LaneEvent<Event>, at now: Duration) -> (state: State, effects: [Effect])
}
