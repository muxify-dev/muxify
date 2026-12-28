/// An edit of data that all clients share, such as a Window's Browser Tabs. It names what it changes by id, so it still
/// means the same after a long time without the server, and a second copy changes nothing. So it waits for the server with
/// no time limit, and goes again after a break, for as long as the caller keeps it.
public enum EditLane: LaneRule {
    public static let afterBreak = BreakRule.sendAgain

    public enum End: Equatable, Sendable { case answered, refused }
    public enum State: Equatable, Sendable { case waiting, sending, ended(End) }
    public enum Event: Sendable { case answered, refused, channelEnded, deadline }
    public enum Effect: Equatable, Sendable { case send, settled(End) }

    public static func step(_ state: State, _ event: LaneEvent<Event>, at now: Duration = .zero)
        -> (state: State, effects: [Effect]) {
        switch (state, event) {
        case (.waiting, .connected): (.sending, [.send])
        // The answer to a send that the client gave up on.
        case (.waiting, .input(.answered)), (.sending, .input(.answered)): (.ended(.answered), [.settled(.answered)])
        case (.waiting, .input(.refused)), (.sending, .input(.refused)): (.ended(.refused), [.settled(.refused)])
        case (.sending, .lost), (.sending, .input(.channelEnded)), (.sending, .input(.deadline)): (.waiting, [])
        default: (state, [])
        }
    }
}
