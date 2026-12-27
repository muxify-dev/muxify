/// A notice can say how much input was lost without keeping what the user typed.
public struct DroppedInput: Equatable, Sendable {
    public enum What: Equatable, Sendable {
        case keys(Int), paste
    }

    public let pane: PaneID
    public let what: What

    public init(pane: PaneID, what: What) {
        self.pane = pane
        self.what = what
    }
}
