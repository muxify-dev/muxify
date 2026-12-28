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
    /// The Host of the Window. Nil for a Window of this Mac, the only one whose dev servers the local scanner may look for.
    let host: String?
    /// The shared Tabs in their order, with the Tabs that only this Mac has between them: an empty one, and one whose
    /// address no Window can hold.
    private(set) var tabs: [BrowserTab] = []
    /// The shared Tabs as this Browser saw them last.
    @ObservationIgnored private var followed: WindowTabs
    /// The view that tmux has.
    @ObservationIgnored var savedView: BrowserView
    private(set) var activeTabID: UUID?
    /// Shows the Browser only while it has a Tab.
    private(set) var layout: PanelLayout
    var focusRequest: FocusRequest? {
        didSet { if focusRequest != nil { onFocusRequest?(self) } }
    }
    /// The Closes of the Window, from every client, with those that only this Mac has. The newest last.
    private var closed: [ClosedTabs]
    /// The history of each Tab that this Mac closed, by its id. Another client's closed Tab comes back with no history.
    @ObservationIgnored private var closedHistories: [UUID: Any] = [:]

    @ObservationIgnored var onChange: ((Browser) -> Void)?
    /// A change of the shared Tabs, which the Browser shows already.
    @ObservationIgnored var onEdit: ((Browser, TabEdit) -> Void)?
    /// Called when the Terminal or the Browser appears or disappears.
    @ObservationIgnored var onShownChange: ((Browser) -> Void)?
    @ObservationIgnored var onCopyURL: ((String) -> Void)?
    /// Called when a Close took out more pages than the Window can keep, with the number that can come back and the
    /// number that cannot.
    @ObservationIgnored var onCloseTooLarge: ((_ kept: Int, _ lost: Int) -> Void)?
    /// Called when something asks for Focus in this Browser, before the page or the address field takes it.
    @ObservationIgnored var onFocusRequest: ((Browser) -> Void)?
    /// The Topic of the Window, for the History entries of its pages.
    @ObservationIgnored var topicID: () -> String? = { nil }
    let history: BrowserHistory
    /// The clock of its Tabs' page waits.
    private let scheduler: any Scheduler

    init(windowID: String, stored: StoredBrowser, host: String? = nil, history: BrowserHistory = .shared,
         scheduler: any Scheduler = SystemScheduler.shared) {
        self.windowID = windowID
        self.scheduler = scheduler
        self.host = host
        self.history = history
        layout = stored.view.layout
        followed = stored.tabs
        closed = stored.tabs.closed
        savedView = stored.view
        tabs = followed.tabs.map { makeTab($0) }
        if tabs.isEmpty {
            layout.closeBrowser()
        } else {
            activeTabID = tabs[stored.activeTab].id
        }
    }

    var activeTab: BrowserTab? {
        tabs.first { $0.id == activeTabID }
    }

    /// Its Tabs, with those that only this Mac has.
    var windowTabs: [WindowTab] { tabs.map(Self.windowTab) }

    var stored: StoredBrowser {
        StoredBrowser(tabs: WindowTabs(windowTabs), view: BrowserView(activeTab: activeTabID, layout: layout))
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

    func close(_ tab: BrowserTab) { close([tab]) }

    /// One Close, so Reopen Closed Tab brings back all its Tabs that have a page. Closing the last Tab closes the Browser.
    func close(_ closing: [BrowserTab]) {
        let places = tabs.enumerated().filter { place in closing.contains { $0 === place.element } }
        guard !places.isEmpty else { return }
        let pages = places.filter(\.element.hasPage)
        let entry = ClosedTabs(id: UUID(), tabs: pages.map { ClosedTab(tab: Self.windowTab($0.element), index: $0.offset) })
        if !pages.isEmpty {
            for page in pages { closedHistories[page.element.id] = page.element.interactionState }
            setClosed(closed + [entry])
        }
        for place in places {
            place.element.close()
            remove(at: tabs.firstIndex { $0 === place.element }!)
        }
        let shared = Set(places.map(\.element).filter(isShared).map(\.id))
        if !shared.isEmpty {
            onEdit?(self, .close(places.map(\.element.id).filter(shared.contains), entry: entry.id))
            let kept = ClosedTabs(id: entry.id, tabs: entry.tabs.filter { shared.contains($0.tab.id) }).keptCount
            if kept < pages.count { onCloseTooLarge?(kept, pages.count - kept) }
        }
        changed()
    }

    /// The active Tab stays, and Focus stays where it is.
    func closeOtherTabs() {
        close(tabs.filter { $0.id != activeTabID })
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

    var canReopenClosedTab: Bool { newestClosed != nil }

    private var newestClosed: ClosedTabs? { WindowTabs(windowTabs, closed: closed).newestClosed }

    /// Brings back the Tabs of the newest Close, from whichever client it came, at their old positions. The first one gets
    /// Focus. A Tab that this Mac closed has its back and forward history.
    func reopenClosedTab() {
        guard let entry = newestClosed else { return }
        let back = entry.tabs.filter { old in !tabs.contains { $0.id == old.tab.id } }
        let reopened = back.map { old in
            let tab = makeTab(old.tab, interactionState: closedHistories[old.tab.id])
            tabs.insert(tab, at: min(max(old.index, 0), tabs.count))
            return tab
        }
        activeTabID = reopened.first?.id
        setClosed(closed.filter { $0.id != entry.id })
        if followed.closed.contains(where: { $0.id == entry.id }) {
            onEdit?(self, .reopen(entry.id))
        } else {
            reopened.forEach(share)
        }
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
    static func follow(_ lists: [(browser: Browser, tabs: WindowTabs)]) {
        for (browser, tabs) in lists where browser.followed.closed != tabs.closed { browser.followClosed(tabs.closed) }
        let changed = lists.filter { $0.browser.followed.tabs != $0.tabs.tabs }.map { (browser: $0.browser, tabs: $0.tabs.tabs) }
        guard !changed.isEmpty else { return }
        var left = Dictionary(changed.flatMap { $0.browser.leave($0.tabs) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (browser, tabs) in changed { browser.arrange(tabs, adopting: &left) }
        left.values.forEach { $0.close() }
    }

    /// Keeps Tabs that the server refused as Tabs of this Mac only.
    func keepLocal(_ ids: Set<UUID>) {
        followed.tabs.removeAll { ids.contains($0.id) }
    }

    /// A Close that the Window forgot goes. One that only this Mac has stays at its place.
    private func followClosed(_ shared: [ClosedTabs]) {
        let gone = Set(followed.closed.map(\.id)).subtracting(shared.map(\.id))
        followed.closed = shared
        setClosed(shared.reduce(into: closed.filter { !gone.contains($0.id) }) { closed, entry in
            if let index = closed.firstIndex(where: { $0.id == entry.id }) { closed[index] = entry } else { closed.append(entry) }
        })
    }

    private func setClosed(_ new: [ClosedTabs]) {
        closed = new.suffix(ClosedTabs.countLimit)
        let ids = Set(closed.flatMap { $0.tabs.map(\.tab.id) })
        closedHistories = closedHistories.filter { ids.contains($0.key) }
    }

    /// Takes out the Tabs that are no longer in the shared list.
    private func leave(_ shared: [WindowTab]) -> [BrowserTab] {
        let gone = Set(followed.tabs.map(\.id)).subtracting(shared.map(\.id))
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
        followed.tabs = shared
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

    private func isShared(_ tab: BrowserTab) -> Bool { followed.tabs.contains { $0.id == tab.id } }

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
        guard let old = followed.tabs.first(where: { $0.id == tab.id }) else { return share(tab) }
        guard old != new, WindowTab.canShare(new.url) else { return }
        onEdit?(self, .navigate(new.id, url: new.url, title: new.title))
    }

    private func titleChanged(_ tab: BrowserTab) {
        let new = Self.windowTab(tab)
        // Another client gave the Tab another page, which has its own title.
        guard let old = followed.tabs.first(where: { $0.id == tab.id }), old.url == new.url, old != new else { return }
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

    private func makeTab(_ url: URL?) -> BrowserTab {
        let tab = BrowserTab(url: url, host: host, scheduler: scheduler)
        bind(tab)
        return tab
    }

    private func makeTab(_ shared: WindowTab, interactionState: Any? = nil) -> BrowserTab {
        let tab = BrowserTab(id: shared.id, url: shared.url == "about:blank" ? nil : URL(string: shared.url), title: shared.title,
                             host: host, interactionState: interactionState, restored: true, scheduler: scheduler)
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
