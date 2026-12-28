import Foundation

/// One change of a Window's Tabs, which names its Tabs by id, so it means the same on a list that another client changed
/// first (ADR 0148). A client can send an edit late or twice: an edit of a Tab that is gone, and an `open` of a Tab that
/// is there, change nothing. For `navigate` and `place`, the last one to arrive wins.
public enum TabEdit: Codable, Hashable, Sendable {
    /// Puts Tabs at a position, else at the end. The client makes their ids. A Tab whose page the Window shows already is
    /// not opened (`WindowTabs.tabsInstead`), except with `again`: the user typed that address into a new Tab.
    case open([WindowTab], at: Int?, again: Bool? = nil)
    /// `entry` is the id that the client gives this Close, for Reopen Closed Tab.
    case close([UUID], entry: UUID)
    /// Brings back every Tab of the Close `entry`, each at its old place. It changes nothing when another client was first.
    case reopen(UUID)
    /// Moves Tabs to the end of another Window's Tabs, in one write of both Windows.
    case move([UUID], toWindow: WindowID)
    /// Moves a Tab before another one, or to the end.
    case place(UUID, before: UUID?)
    case navigate(UUID, url: String, title: String)
    /// The title of a page, only while the Tab still has that page: a client that shows an older page of the Tab does not
    /// bring it back.
    case retitle(UUID, url: String, title: String)

    private enum OpenCodingKeys: String, CodingKey { case _0 = "tabs", at, again }
    private enum CloseCodingKeys: String, CodingKey { case _0 = "tabs", entry }
    private enum ReopenCodingKeys: String, CodingKey { case _0 = "entry" }
    private enum MoveCodingKeys: String, CodingKey { case _0 = "tabs", toWindow = "to_window" }
    private enum PlaceCodingKeys: String, CodingKey { case _0 = "tab", before }
    private enum NavigateCodingKeys: String, CodingKey { case _0 = "tab", url, title }
    private enum RetitleCodingKeys: String, CodingKey { case _0 = "tab", url, title }

    /// The address that the edit brings to the Window and that no Window can hold.
    var unsharedURL: String? {
        switch self {
        case .open(let tabs, _, _): tabs.map(\.url).first { !WindowTab.canShare($0) }
        case .navigate(_, let url, _): WindowTab.canShare(url) ? nil : url
        case .close, .reopen, .move, .place, .retitle: nil
        }
    }

    var isReopen: Bool { if case .reopen = self { true } else { false } }

    /// The edit for the Tabs that an `open` found in place of its own.
    public func using(_ tabsInstead: [UUID: UUID]) -> TabEdit {
        func id(_ id: UUID) -> UUID { tabsInstead[id] ?? id }
        return switch self {
        case .open, .reopen: self
        case .close(let tabs, let entry): .close(tabs.map(id), entry: entry)
        case .move(let tabs, let window): .move(tabs.map(id), toWindow: window)
        case .place(let tab, let before): .place(id(tab), before: before.map(id))
        case .navigate(let tab, let url, let title): .navigate(id(tab), url: url, title: title)
        case .retitle(let tab, let url, let title): .retitle(id(tab), url: url, title: title)
        }
    }
}

extension WindowTabs {
    /// Changes the Tabs as `edit` says, for the Window that the edit names. False when nothing changes. A `move` takes the
    /// Tabs out; `receive` puts them into the other Window. The revision stays: the writer counts it.
    @discardableResult
    public mutating func apply(_ edit: TabEdit) -> Bool {
        let before = (tabs, closed)
        switch edit {
        case .open(let opened, let index, let again):
            var place = min(max(index ?? tabs.count, 0), tabs.count)
            for new in opened where self[new.id] == nil && !isClosed(new.id) && (again == true || tab(showing: new.url) == nil) {
                tabs.insert(new, at: place)
                place += 1
            }
        case .close(let ids, let entry):
            keepClosed(ids, entry: entry)
            tabs.removeAll { ids.contains($0.id) }
        case .reopen(let entry):
            guard let index = closed.firstIndex(where: { $0.id == entry }) else { break }
            for old in closed.remove(at: index).tabs.sorted(by: { $0.index < $1.index }) where self[old.tab.id] == nil {
                tabs.insert(old.tab, at: min(max(old.index, 0), tabs.count))
            }
        case .move(let ids, _):
            tabs.removeAll { ids.contains($0.id) }
        case .place(let id, let next):
            guard id != next, let tab = self[id], next.map({ self[$0] != nil }) ?? true else { break }
            tabs.removeAll { $0.id == id }
            tabs.insert(tab, at: next.flatMap { next in tabs.firstIndex { $0.id == next } } ?? tabs.count)
        case .navigate(let id, let url, let title):
            replace(WindowTab(id: id, url: url, title: title))
        case .retitle(let id, let url, let title):
            if self[id]?.url == url { replace(WindowTab(id: id, url: url, title: title)) }
        }
        return (tabs, closed) != before
    }

    /// Puts the Tabs that a `move` took out of another Window at the end.
    @discardableResult
    public mutating func receive(_ moved: [WindowTab]) -> Bool {
        let new = moved.filter { self[$0.id] == nil }
        tabs += new
        return !new.isEmpty
    }

    /// After `apply(edit)`: for each Tab that an `open` did not open, the Tab that shows its page.
    public func tabsInstead(of edit: TabEdit) -> [UUID: UUID] {
        guard case .open(let opened, _, _) = edit else { return [:] }
        return Dictionary(opened.compactMap { tab in
            self[tab.id] == nil ? self.tab(showing: tab.url).map { (tab.id, $0.id) } : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The newest Close that Reopen Closed Tab can bring back. One that a client could not finish names Tabs that are open.
    public var newestClosed: ClosedTabs? { closed.last { $0.tabs.contains { self[$0.tab.id] == nil } } }

    private func isClosed(_ id: UUID) -> Bool { closed.contains { $0.tabs.contains { $0.tab.id == id } } }

    /// Keeps the Tabs with a page as the Close `entry`. A close that did only its first half has the entry already.
    private mutating func keepClosed(_ ids: [UUID], entry: UUID) {
        let new = tabs.enumerated().filter { ids.contains($1.id) && $1.url != "about:blank" }.map { ClosedTab(tab: $1, index: $0) }
        guard !new.isEmpty else { return }
        let old = closed.first { $0.id == entry }?.tabs.filter { !ids.contains($0.tab.id) || self[$0.tab.id] == nil } ?? []
        closed = (closed.filter { $0.id != entry } + [ClosedTabs(id: entry, tabs: (old + new).sorted { $0.index < $1.index })]).limited
    }

    public subscript(id: UUID) -> WindowTab? { tabs.first { $0.id == id } }

    private func tab(showing url: String) -> WindowTab? {
        let key = TabURL.matchKey(url)
        return tabs.first { TabURL.matchKey($0.url) == key }
    }

    private mutating func replace(_ tab: WindowTab) {
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) { tabs[index] = tab }
    }
}
