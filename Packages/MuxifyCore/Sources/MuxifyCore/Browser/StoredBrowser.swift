/// A Window's Browser as its tmux Window options hold it (ADR 0003): its Tabs, and what the Window shows of them.
public struct StoredBrowser: Hashable, Sendable {
    public var tabs: WindowTabs
    public var view: BrowserView

    public init(tabs: WindowTabs = WindowTabs(), view: BrowserView = BrowserView()) {
        self.tabs = tabs
        self.view = view
    }

    /// The Browser of a Window whose Tabs have no ids, as an older Muxify writes it.
    public init(tabURLs: [String], titles: [String] = [], activeTab: Int = 0, layout: PanelLayout = PanelLayout(), window: String = "") {
        let tabs = WindowTabs(urls: tabURLs, titles: titles, window: window)
        self.init(tabs: tabs, view: BrowserView(activeTab: tabs.id(at: activeTab), layout: layout))
    }

    /// The Browser as `window` has it, from a message that does not say its Window and has no ids.
    func inWindow(_ window: String) -> StoredBrowser {
        tabs.revision > 0 ? self : StoredBrowser(tabURLs: tabURLs, titles: titles, activeTab: activeTab, layout: layout, window: window)
    }

    public init(layout: PanelLayout) { self.init(view: BrowserView(layout: layout)) }

    public var tabURLs: [String] { tabs.urls }
    public var titles: [String] { tabs.titles }
    public var activeTab: Int { tabs.position(of: view.activeTab) }
    public var layout: PanelLayout { view.layout }

    /// `set-option` arguments that write this state onto `windowID`, over the Tabs that it has. The ids stay as they are, so
    /// the next `WindowTabEditor` sees that this write was not an edit.
    public func setOptionArgs(windowID: String) -> [String] {
        Self.setOptionArgs(tabs.sharedOptionValues + view.optionValues(tabs: tabs), windowID: windowID)
    }

    static func setOptionArgs(_ values: [(option: String, value: String?)], windowID: String) -> [String] {
        Array(values.flatMap { option, value in
            value.map { ["set-option", "-wq", "-t", windowID, option, $0, ";"] }
                ?? ["set-option", "-wqu", "-t", windowID, option, ";"]
        }.dropLast())
    }
}
