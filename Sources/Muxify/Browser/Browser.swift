import Foundation
import Observation
import MuxifyCore

/// A Window's Browser: its Tabs, and what the Window shows of its Terminal
/// and Browser. It reports each change of its Tabs as an edit, and follows the
/// list that all clients of the Window share (ADR 0148). What the Window shows is
/// written back onto the tmux Window (ADR 0003).
@Observable
final class Browser {
    /// Where the panel puts Focus once it shows the active Tab.
    enum FocusRequest { case addressBar, page }

    let windowID: String
    /// The local scanner must never use a remote Window ID against local tmux.
    let discoversLocalServers: Bool
    /// The shared Tabs in their order, with the Tabs that only this Mac has between them: an empty one, and one whose
    /// address no Window can hold.
    private(set) var tabs: [BrowserTab] = []
    /// The shared Tabs as this Browser saw them last.
    @ObservationIgnored private var followed: [WindowTab]
    /// The view that tmux has.
    @ObservationIgnored var savedView: BrowserView
    private(set) var activeTabID: UUID?
    /// Shows the Browser only while it has a Tab.
    private(set) var layout: PanelLayout
    var focusRequest: FocusRequest? {
        didSet { if focusRequest != nil { onFocusRequest?(self) } }
    }
    /// Newest last. Kept only while the app runs: tmux stores open Tabs, not closed ones.
    private var closedTabs: [ClosedTab] = []
    private static let closedTabLimit = 20

    /// Enough of a closed Tab to bring it back where it was, with its history.
    private struct ClosedTab {
        let url: URL
        let index: Int
        let interactionState: Any?
    }

    @ObservationIgnored var onChange: ((Browser) -> Void)?
    /// A change of the shared Tabs, which the Browser shows already.
    @ObservationIgnored var onEdit: ((Browser, TabEdit) -> Void)?
    /// Called when the Terminal or the Browser appears or disappears.
    @ObservationIgnored var onShownChange: ((Browser) -> Void)?
    @ObservationIgnored var onCopyURL: ((String) -> Void)?
    /// Called when something asks for Focus in this Browser, before the page or the address field takes it.
    @ObservationIgnored var onFocusRequest: ((Browser) -> Void)?
    /// The Topic of the Window, for the History entries of its pages.
    @ObservationIgnored var topicID: () -> String? = { nil }
    let history: BrowserHistory
    /// The clock of its Tabs' page waits.
    private let scheduler: any Scheduler

    init(windowID: String, stored: StoredBrowser, discoversLocalServers: Bool = true, history: BrowserHistory = .shared,
         scheduler: any Scheduler = SystemScheduler.shared) {
        self.windowID = windowID
        self.scheduler = scheduler
        self.discoversLocalServers = discoversLocalServers
        self.history = history
        layout = stored.view.layout
        followed = stored.tabs.tabs
        savedView = stored.view
        tabs = followed.map(makeTab)
        if tabs.isEmpty {
            layout.closeBrowser()
        } else {
            activeTabID = tabs[stored.activeTab].id
        }
    }

    var activeTab: BrowserTab? {
        tabs.first { $0.id == activeTabID }
    }

    var stored: StoredBrowser {
        StoredBrowser(tabs: WindowTabs(tabs.map(Self.windowTab)), view: BrowserView(activeTab: activeTabID, layout: layout))
    }

    /// What the Window shows. While the active Tab is only on this Mac, the shared Tab before it takes its place.
    var view: BrowserView {
        let end = tabs.firstIndex { $0.id == activeTabID }.map { $0 + 1 } ?? 0
        let active = tabs[..<end].last(where: isShared) ?? tabs.first(where: isShared)
        return BrowserView(activeTab: active?.id, layout: layout)
    }

    /// The command that writes `view`.
    var viewCommand: ViewCommand {
        let view = view
        return .setBrowserView(window: windowID, view: view, position: tabs.filter(isShared).firstIndex { $0.id == view.activeTab })
    }

    func toggle(_ side: PanelLayout.Side) {
        changeLayout { $0.toggle(side) }
        changed()
    }

    func toggleMaximize(_ side: PanelLayout.Side, sidebarShown: Bool) {
        changeLayout { $0.toggleMaximize(side, sidebarShown: sidebarShown) }
        changed()
    }

    func commitMaximize() {
        changeLayout { $0.commitMaximize() }
        changed()
    }

    func reveal(_ side: PanelLayout.Side) {
        changeLayout { $0.reveal(side) }
        changed()
    }

    /// Asks the panel for Focus: the page, or the address field of a blank Tab.
    func requestFocus() {
        focusRequest = activeTab?.hasPage == true ? .page : .addressBar
    }

    /// A shown Browser always has a Tab: an empty one gets a blank Tab to type
    /// into. A hidden blank Tab is nothing worth keeping (or badging in the sidebar).
    private func changeLayout(_ change: (inout PanelLayout) -> Void) {
        let before = layout
        change(&layout)
        guard layout != before else { return }
        if layout.shows(.browser), !before.shows(.browser) {
            if tabs.isEmpty { appendTab(nil) }
            if activeTab?.hasPage == false { focusRequest = .addressBar }
        } else if !layout.shows(.browser), before.shows(.browser) {
            dropBlankTabs()
        }
        if layout.shows(.terminal) != before.shows(.terminal) || layout.shows(.browser) != before.shows(.browser) {
            onShownChange?(self)
        }
    }

    private func dropBlankTabs() {
        let blank = tabs.filter { !$0.hasPage }
        guard !blank.isEmpty else { return }
        blank.forEach { $0.close() }
        tabs.removeAll { !$0.hasPage }
        if activeTab == nil { activeTabID = tabs.last?.id }
        // An older Muxify shares its empty Tabs.
        let shared = blank.filter(isShared)
        if !shared.isEmpty { onEdit?(self, .close(shared.map(\.id), entry: UUID())) }
    }

    /// Shows `url` in a Tab, as `TabOpening` says, and shows the Browser.
    @discardableResult
    func open(_ url: URL) -> BrowserTab {
        let tab: BrowserTab
        switch TabOpening(url.absoluteString, tabURLs: tabs.map(\.urlString),
                          activeTab: tabs.firstIndex { $0.id == activeTabID }) {
        case .activate(let index):
            tab = tabs[index]
            activeTabID = tab.id
        case .load(let index):
            tab = tabs[index]
            tab.load(url)
        case .append:
            tab = appendTab(url)
            share(tab)
        }
        changeLayout { $0.show(.browser) }
        changed()
        return tab
    }

    func newTab() {
        appendTab(nil)
        focusRequest = .addressBar
        changeLayout { $0.show(.browser) }
        changed()
    }

    /// Closing the last Tab closes the Browser. A Tab with a page can be reopened.
    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if tab.hasPage, let url = URL(string: tab.urlString) {
            closedTabs.append(ClosedTab(url: url, index: index, interactionState: tab.interactionState))
            if closedTabs.count > Self.closedTabLimit { closedTabs.removeFirst() }
        }
        tab.close()
        remove(at: index)
        if isShared(tab) { onEdit?(self, .close([tab.id], entry: UUID())) }
        changed()
    }

    /// The Tab that takes the place of the active one becomes active. With no Tab, the Browser closes.
    private func remove(at index: Int) {
        let tab = tabs.remove(at: index)
        if tabs.isEmpty {
            activeTabID = nil
            changeLayout { $0.closeBrowser() }
        } else if activeTabID == tab.id {
            activeTabID = tabs[min(index, tabs.count - 1)].id
        }
    }

    /// The user's close, from the panel, a menu or ⌘W: the Tab shown next takes Focus,
    /// as the closed Tab's page had it. An Agent's `close` leaves Focus where it is.
    func closeAndFocus(_ tab: BrowserTab) {
        close(tab)
        focusShownTab()
    }

    func closeActiveTab() {
        if let activeTab { closeAndFocus(activeTab) }
    }

    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Brings back the newest closed Tab at its old position, with its back
    /// and forward history, and gives it Focus.
    func reopenClosedTab() {
        guard let closed = closedTabs.popLast() else { return }
        let tab = makeTab(closed.url, interactionState: closed.interactionState, restored: true)
        tabs.insert(tab, at: min(closed.index, tabs.count))
        activeTabID = tab.id
        share(tab)
        changeLayout { $0.reveal(.browser) }
        requestFocus()
        changed()
    }

    func moveTab(_ tab: BrowserTab, to destination: Browser) {
        guard destination !== self,
              let index = tabs.firstIndex(where: { $0 === tab }),
              !destination.tabs.contains(where: { $0 === tab }) else { return }
        remove(at: index)
        destination.bind(tab)
        destination.tabs.append(tab)
        destination.activeTabID = tab.id
        destination.changeLayout { $0.show(.browser) }
        if isShared(tab), let window = WindowID(rawValue: destination.windowID) { onEdit?(self, .move([tab.id], toWindow: window)) }
        changed()
        destination.changed()
    }

    func select(_ tab: BrowserTab) {
        guard activeTabID != tab.id else { return }
        activeTabID = tab.id
        changed()
    }

    func jumpTo(_ tab: BrowserTab) {
        guard tabs.contains(where: { $0.id == tab.id }) else { return }
        select(tab)
        changeLayout { $0.show(.browser) }
        requestFocus()
        changed()
    }

    func selectTab(offset: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == activeTabID }), tabs.count > 1 else { return }
        select(tabs[(index + offset + tabs.count) % tabs.count])
        focusShownTab()
    }

    /// Gives Focus to the Tab the panel shows, when the panel shows. The page that had Focus goes with its Tab, so
    /// the Tab shown next must take it; and a click anywhere in the panel ends here.
    func focusShownTab() {
        if layout.shows(.browser), activeTab != nil { requestFocus() }
    }

    // MARK: - The shared list

    /// Shows the shared Tabs of each Browser's Window. A Tab that another client closed closes here with its page, and one
    /// that it moved to another of these Browsers keeps its page. A new Tab takes no Focus and shows no Browser.
    static func follow(_ lists: [(browser: Browser, tabs: [WindowTab])]) {
        let changed = lists.filter { $0.browser.followed != $0.tabs }
        guard !changed.isEmpty else { return }
        var left = Dictionary(changed.flatMap { $0.browser.leave($0.tabs) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (browser, tabs) in changed { browser.arrange(tabs, adopting: &left) }
        left.values.forEach { $0.close() }
    }

    /// Keeps Tabs that the server refused as Tabs of this Mac only.
    func keepLocal(_ ids: Set<UUID>) {
        followed.removeAll { ids.contains($0.id) }
    }

    /// Takes out the Tabs that are no longer in the shared list.
    private func leave(_ shared: [WindowTab]) -> [BrowserTab] {
        let gone = Set(followed.map(\.id)).subtracting(shared.map(\.id))
        let left = tabs.filter { gone.contains($0.id) }
        // A Browser that gets another Tab in the same change stays open.
        guard left.count < tabs.count || shared.isEmpty else {
            tabs = []
            activeTabID = nil
            return left
        }
        for tab in left { remove(at: tabs.firstIndex { $0 === tab }!) }
        return left
    }

    private func arrange(_ shared: [WindowTab], adopting moved: inout [UUID: BrowserTab]) {
        let old = tabs
        followed = shared
        var arranged = shared.map { new in
            if let tab = old.first(where: { $0.id == new.id }) { return tab }
            // The user opened the page here while the Window could not take it, and another client shares it now.
            if let tab = old.first(where: { tab in tab.urlString == new.url && !shared.contains { $0.id == tab.id } }) {
                if activeTabID == tab.id { activeTabID = new.id }
                tab.take(id: new.id)
                return tab
            }
            guard let tab = moved.removeValue(forKey: new.id) else { return makeTab(new) }
            bind(tab)
            return tab
        }
        for (index, tab) in old.enumerated() where !arranged.contains(where: { $0 === tab }) {
            let before = old[..<index].last.flatMap { last in arranged.firstIndex { $0 === last } }
            arranged.insert(tab, at: before.map { $0 + 1 } ?? 0)
        }
        if !arranged.elementsEqual(old, by: ===) { tabs = arranged }
        if activeTab == nil { activeTabID = tabs.first?.id }
        for new in shared { tabs.first { $0.id == new.id }?.follow(new) }
    }

    private func isShared(_ tab: BrowserTab) -> Bool { followed.contains { $0.id == tab.id } }

    private static func windowTab(_ tab: BrowserTab) -> WindowTab {
        WindowTab(id: tab.id, url: tab.hasPage ? tab.urlString : "about:blank", title: tab.hasPage ? tab.title : "")
    }

    /// Puts a Tab of this Mac on the shared list, at the place that it has here.
    private func share(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }), WindowTab.canShare(tab.urlString) else { return }
        let place = tabs[index...].contains(where: isShared) ? tabs[..<index].count(where: isShared) : nil
        onEdit?(self, .open([Self.windowTab(tab)], at: place, again: true))
    }

    private func pageChanged(_ tab: BrowserTab) {
        let new = Self.windowTab(tab)
        guard let old = followed.first(where: { $0.id == tab.id }) else { return share(tab) }
        guard old != new, WindowTab.canShare(new.url) else { return }
        onEdit?(self, .navigate(new.id, url: new.url, title: new.title))
    }

    private func titleChanged(_ tab: BrowserTab) {
        let new = Self.windowTab(tab)
        // Another client gave the Tab another page, which has its own title.
        guard let old = followed.first(where: { $0.id == tab.id }), old.url == new.url, old != new else { return }
        onEdit?(self, .retitle(new.id, url: new.url, title: new.title))
    }

    /// Releases every Tab's web content (the Window is gone).
    func tearDown() {
        tabs.forEach { $0.close() }
    }

    @discardableResult
    private func appendTab(_ url: URL?) -> BrowserTab {
        let tab = makeTab(url)
        tabs.append(tab)
        activeTabID = tab.id
        return tab
    }

    private func makeTab(_ url: URL?, title: String = "", interactionState: Any? = nil, restored: Bool = false) -> BrowserTab {
        let tab = BrowserTab(url: url, title: title, interactionState: interactionState, restored: restored, scheduler: scheduler)
        bind(tab)
        return tab
    }

    private func makeTab(_ shared: WindowTab) -> BrowserTab {
        let tab = BrowserTab(id: shared.id, url: shared.url == "about:blank" ? nil : URL(string: shared.url), title: shared.title,
                             restored: true, scheduler: scheduler)
        bind(tab)
        return tab
    }

    private func bind(_ tab: BrowserTab) {
        // A click on a link is a request to read the page, so the new Tab takes Focus.
        tab.onOpenInNewTab = { [weak self] in
            self?.open($0)
            self?.requestFocus()
        }
        tab.onURLChange = { [weak self, weak tab] in
            guard let self, let tab else { return }
            pageChanged(tab)
            changed()
        }
        tab.onCopyURL = { [weak self] in self?.onCopyURL?($0) }
        tab.onVisit = { [weak self] url, title, visit in
            guard let self else { return }
            history.record(url: url, title: title, visit: visit, topic: topicID())
        }
        tab.onTitleChange = { [weak self, weak tab] url, title in
            guard let self, let tab else { return }
            if let url { history.updateTitle(of: url, to: title) }
            titleChanged(tab)
            changed()
        }
    }

    private func changed() {
        onChange?(self)
    }
}
