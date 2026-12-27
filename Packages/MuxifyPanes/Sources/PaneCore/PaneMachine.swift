/// The app supplies events and runs the returned actions in order. Only the app starts timers or writes to a link.
public protocol PaneMachine {
    associatedtype Event
    associatedtype Action
    mutating func handle(_ event: Event) -> [Action]
}
