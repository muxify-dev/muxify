import Foundation

/// What one Batch types into a Pane.
public enum PaneEntry<Key: Equatable & Sendable>: Equatable, Sendable {
    /// Keys by name. A prefix and its key are one input, so a break cannot part them.
    case keys([Key])
    case text(String)
    case paste(String)
    /// The bytes that a Surface made for the mouse. They are of the moment they were made in.
    case mouse(Data)

    /// A mouse report belongs to the old picture. Other input waits in the caller's existing queue.
    public var switchCount: Int? {
        switch self {
        case .keys(let keys): keys.count
        case .text(let text), .paste(let text): text.count
        case .mouse: nil
        }
    }
}
