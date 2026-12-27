import Foundation

/// One Tab of a Window as the Host Server pushes it in the `snapshot` and `topic` items (ADR 0127).
public struct TabSummary: Codable, Hashable, Sendable {
    /// The id that a `TabEdit` names. Nil for a queued open, which is not on the Window's list yet, and from an older Host.
    public var id: UUID?
    public var url: String
    /// The title that the Mac stored for the Tab (ADR 0134), else the last title that Browser History recorded for the
    /// page while it is on; empty when there is none.
    public var title: String
    public var active: Bool

    public init(id: UUID? = nil, url: String, title: String, active: Bool) {
        self.id = id
        self.url = url
        self.title = title
        self.active = active
    }
}

/// The Tabs of each Window for the Host Server's pushes, as `browser_tabs` reads them (ADR 0084), with the queued opens
/// applied. A push is computed on each tmux change, so this keeps what it read (ADR 0127):
///
/// - Each Window's Tabs, by the tmux options that they come from. A change that leaves those options as they were
///   reads nothing.
/// - Each title that Browser History had, by URL. When a Window's Tabs change, Browser History is read only for the
///   URLs that have no title here. A URL that no Window's Tabs have any more is forgotten, so it is read again when a
///   Tab opens it again.
public final class TabSummaries: @unchecked Sendable {
    private let history: BrowserHistoryStore
    private let lock = NSLock()
    // Only under `lock`.
    private var windows: [String: (source: Source, tabs: [BrowserAgentTab])] = [:]
    private var titles: [String: String] = [:]

    private struct Source: Equatable {
        var stored: StoredBrowser
        var openRequests: [String]
        var history: Bool
    }

    public init(paths: MuxifyPaths) {
        history = BrowserHistoryStore(paths: paths)
    }

    /// The Tabs of `window`. With `history` false, no title is read and every title is empty.
    public func tabs(of window: TmuxWindow, history: Bool) -> [TabSummary] {
        let source = Source(stored: window.storedBrowser, openRequests: window.openRequests, history: history)
        return lock.withLock {
            let tabs: [BrowserAgentTab]
            if let known = windows[window.id], known.source == source {
                tabs = known.tabs
            } else {
                tabs = window.storedBrowser.agentTabs(opening: window.openRequests)
                windows[window.id] = (source, tabs)
                forgetUnlistedTitles()
                if history { readTitles(of: tabs.map(\.url)) }
            }
            let stored = window.storedBrowser.tabs.tabs
            return tabs.enumerated().map { index, tab in
                let id = stored.indices.contains(index) && stored[index].url == (tab.url.isEmpty ? "about:blank" : tab.url) ? stored[index].id : nil
                let recorded = history ? titles[tab.url] ?? "" : ""
                return TabSummary(id: id, url: tab.url, title: tab.title.isEmpty ? recorded : tab.title, active: tab.active)
            }
        }
    }

    /// `tabs(of:history:)` as a function of the Window alone.
    public func reader(history: Bool) -> @Sendable (TmuxWindow) -> [TabSummary] {
        { [self] window in tabs(of: window, history: history) }
    }

    private func readTitles(of urls: [String]) {
        let unknown = urls.filter { !$0.isEmpty && titles[$0] == nil }
        guard !unknown.isEmpty, let found = try? history.titles(for: unknown) else { return }
        titles.merge(found) { _, new in new }
    }

    private func forgetUnlistedTitles() {
        let listed = Set(windows.values.flatMap { $0.tabs.map(\.url) })
        titles = titles.filter { listed.contains($0.key) }
    }
}
