import AppKit
import MuxifyCore
import Observation

/// Which of its two views a Pane shows. A Pane that has only its Terminal View never has one of these.
enum ChatOrTerminal: Equatable {
    case chat, terminal
}

/// Where the list of a Pane stands, so coming back to the Pane puts it there again.
enum ChatScrollAnchor: Equatable {
    /// The last row is in view, and a new row keeps it there.
    case end
    case offset(CGFloat)
}

/// One App Window's Chat View: the Entries of the conversation of the Window's active Pane, in the Terminal's place
/// (ADR 0108). Made on first use, as a `GitView` is, and kept while the Window lives. The store tells it which Pane to
/// follow; it subscribes through the Window's link, so a Local and a Remote App Window differ only in the link.
///
/// It holds the Entries of the one conversation that it shows, and nothing for the Panes it left: following a Pane again
/// opens its conversation again, and only the scroll anchors are kept for each Pane.
@MainActor
@Observable
final class ChatView {
    typealias Watcher = (ConversationTarget, Int?, String?, @escaping ([ConversationItem]) -> Void) -> EnvironmentSubscription

    let windowID: String
    /// Subscribes to a conversation through the Window's current link.
    @ObservationIgnored var watcher: Watcher?
    /// A printable key typed while this view has Focus: the store switches the Pane to its Terminal View and sends the key.
    @ObservationIgnored var typedKey: ((NSEvent) -> Void)?
    /// The list, which takes Focus.
    @ObservationIgnored weak var keyView: NSView?

    /// The Pane that the view follows, nil while the Terminal View shows.
    private(set) var paneID: String?
    private(set) var head: ConversationHead?
    /// In index order.
    private(set) var entries: [ConversationEntry] = []

    @ObservationIgnored private var anchors: [String: ChatScrollAnchor] = [:]
    @ObservationIgnored private var subscription: EnvironmentSubscription?
    /// Bumped at each new subscription, so that a late item of an old one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var wantsFocus = false

    init(windowID: String) {
        self.windowID = windowID
    }

    // MARK: Following

    /// Follows the conversation of `paneID`, or none with nil. Following the Pane it follows already changes nothing.
    func follow(_ paneID: String?) {
        guard paneID != self.paneID else { return }
        subscription?.cancel()
        subscription = nil
        self.paneID = paneID
        head = nil
        entries = []
        subscribe(after: nil, have: nil)
    }

    /// The Window's link, or what it serves, changed: subscribes again, asking only for the Entries after the last one that
    /// the view holds.
    func linkChanged() {
        guard paneID != nil else { return }
        subscription?.cancel()
        subscription = nil
        let held = head?.id.flatMap { id in entries.last.map { (after: $0.entry.index, have: id) } }
        subscribe(after: held?.after, have: held?.have)
    }

    private func subscribe(after: Int?, have: String?) {
        guard let paneID, let watcher else { return }
        generation += 1
        let current = generation
        subscription = watcher(.pane(paneID), after, have) { [weak self] items in
            guard let self, self.generation == current else { return }
            self.receive(items)
        }
    }

    /// Ends the subscription. The window is going, or the server it read from is gone.
    func close() {
        follow(nil)
    }

    /// Takes what the feed sent: a new conversation id starts again, and an Entry with the index of one held replaces it.
    func receive(_ items: [ConversationItem]) {
        var next = entries
        var nextHead = head
        for item in items {
            switch item {
            case .head(let new):
                if new.id != nextHead?.id { next = [] }
                // A Transcript that got shorter: the Entries from `count` on are gone.
                next.removeAll { $0.entry.index >= new.count }
                nextHead = new
            case .entry(let new):
                if let last = next.last, new.entry.index > last.entry.index {
                    next.append(new)
                } else if let at = next.firstIndex(where: { $0.entry.index == new.entry.index }) {
                    next[at] = new
                } else {
                    next.insert(new, at: next.firstIndex { $0.entry.index > new.entry.index } ?? next.endIndex)
                }
            case .marker:
                // Markers are drawn by a later change; the plain list has none.
                break
            }
        }
        if next != entries { entries = next }
        if nextHead != head { head = nextHead }
    }

    // MARK: What it says besides the Entries

    /// The Agent and its Status, for the line above the list.
    var statusLine: String? {
        guard let agent = head?.agent else { return nil }
        guard let status = head?.status else { return agent.displayName }
        return "\(agent.displayName) · \(status.rawValue)"
    }

    /// What replaces an empty list: no turn yet, or an Agent that is gone. Nothing while the first `head` has not come.
    var emptyState: String? {
        guard entries.isEmpty, let head else { return nil }
        return head.agent == nil ? "Agent ended" : "No turn yet"
    }

    // MARK: Scroll

    func anchor(for paneID: String?) -> ChatScrollAnchor {
        paneID.flatMap { anchors[$0] } ?? .end
    }

    func setAnchor(_ anchor: ChatScrollAnchor, for paneID: String?) {
        guard let paneID else { return }
        anchors[paneID] = anchor
    }

    // MARK: Focus

    /// Whether keys typed in the window are for the Chat View: its list has Focus.
    var hasKeyFocus: Bool {
        guard let keyView, let window = keyView.window else { return false }
        return window.firstResponder === keyView
    }

    /// Focus once the list is on screen, as a Chat View that has just appeared has none yet.
    func takeFocus() {
        wantsFocus = true
        DispatchQueue.main.async { [weak self] in self?.focusKeyView() }
    }

    func keyViewDidAppear() {
        if wantsFocus { focusKeyView() }
    }

    private func focusKeyView() {
        guard let keyView, let window = keyView.window else { return }
        wantsFocus = false
        if window.firstResponder !== keyView { window.makeFirstResponder(keyView) }
    }
}
