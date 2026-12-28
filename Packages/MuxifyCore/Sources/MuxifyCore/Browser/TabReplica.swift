import Foundation

/// The Tabs of a server's Windows as one client shows them: the lists that the server had last, with the client's own
/// edits on top until the server has answered them (ADR 0148). So a client shows its edit at once, and an older read does
/// not undo it.
public struct TabReplica {
    /// Edits of one Window that go to the server in one request. A second send has the same id.
    public struct Batch: Equatable, Sendable {
        public let id: RequestID
        public let window: WindowID
        public fileprivate(set) var edits: [TabEdit]
    }

    /// By Window id.
    public private(set) var shown: [String: WindowTabs] = [:]
    /// In the order in which the user made them, which is the order to send them in.
    public private(set) var pending: [Batch] = []
    private var stored: [String: WindowTabs] = [:]
    /// The server may have the first batch already, so it takes no more edits.
    private var isFirstSent = false

    public init() {}

    /// Takes the lists of a read. A read that started before the server's last answer has an older revision, and changes
    /// nothing. The same revision with another list is a write of an older Muxify, which does not count it.
    public mutating func read(_ windows: [String: WindowTabs]) {
        for (window, tabs) in windows where tabs.revision >= stored[window]?.revision ?? 0 { stored[window] = tabs }
        show()
    }

    /// Forgets every other Window's list.
    public mutating func keep(only windows: Set<String>) {
        guard stored.keys.contains(where: { !windows.contains($0) }) else { return }
        stored = stored.filter { windows.contains($0.key) }
        show()
    }

    public mutating func add(_ edit: TabEdit, to window: WindowID) {
        if pending.count > (isFirstSent ? 1 : 0), pending[pending.count - 1].window == window {
            pending[pending.count - 1].edits.append(replacingPageEdits: edit)
        } else {
            pending.append(Batch(id: RequestID(UUID().uuidString)!, window: window, edits: [edit]))
        }
        show()
    }

    /// The batch to send now. It stays pending until `answer` or `refuse`.
    public mutating func next() -> Batch? {
        isFirstSent = !pending.isEmpty
        return pending.first
    }

    public mutating func answer(_ batch: RequestID, with edited: EditedTabs) {
        remove(batch)
        read(edited.windows)
    }

    /// Takes the batch off the lists: the server did not change anything.
    public mutating func refuse(_ batch: RequestID) {
        remove(batch)
        show()
    }

    private mutating func remove(_ batch: RequestID) {
        guard pending.first?.id == batch else { return }
        pending.removeFirst()
        isFirstSent = false
    }

    private mutating func show() {
        shown = pending.reduce(stored) { windows, batch in
            var windows = windows
            // A new Window can have an edit before a read lists it.
            for window in WindowTabEditor.windows(of: batch.edits, on: batch.window) where windows[window] == nil {
                windows[window] = WindowTabs()
            }
            return WindowTabEditor.edited(windows, by: batch.edits, in: batch.window.rawValue).windows
        }
    }
}

private extension [TabEdit] {
    /// Only the last page of a Tab matters to other clients, so a page takes the place of the one before it, as in a chain
    /// of redirects.
    mutating func append(replacingPageEdits edit: TabEdit) {
        guard let tab = edit.pageTab else { return append(edit) }
        var edit = edit
        if let index = lastIndex(where: { $0.pageTab == tab }) {
            if case .navigate(_, let old, _) = self[index], case .retitle(_, let url, let title) = edit, old == url {
                edit = .navigate(tab, url: url, title: title)
            }
            remove(at: index)
        }
        append(edit)
    }
}

extension TabEdit {
    /// The Tab whose page or title the edit changes, and nothing else.
    public var pageTab: UUID? {
        switch self {
        case .navigate(let tab, _, _), .retitle(let tab, _, _): tab
        case .open, .close, .reopen, .move, .place: nil
        }
    }
}
