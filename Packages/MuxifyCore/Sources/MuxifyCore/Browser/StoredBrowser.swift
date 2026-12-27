/// A Window's Browser as its tmux Window options hold it (ADR 0003): its Tabs, and what the Window shows of them.
public struct StoredBrowser: Hashable, Sendable {
    public var tabs: WindowTabs
    public var view: BrowserView

    public init(tabs: WindowTabs = WindowTabs(), view: BrowserView = BrowserView()) {
        self.tabs = tabs
        self.view = view
    }

    public init(tabURLs: [String], titles: [String] = [], activeTab: Int = 0, layout: PanelLayout = PanelLayout()) {
        self.init(tabs: WindowTabs(urls: tabURLs, titles: titles), view: BrowserView(activeTab: activeTab, layout: layout))
    }

    public init(layout: PanelLayout) { self.init(view: BrowserView(layout: layout)) }

    public var tabURLs: [String] { tabs.urls }
    public var titles: [String] { tabs.titles }
    public var activeTab: Int { view.activeTab }
    public var layout: PanelLayout { view.layout }

    /// `set-option` arguments that write this state onto `windowID`.
    public func setOptionArgs(windowID: String) -> [String] {
        Array((tabs.optionValues + view.optionValues(hasTabs: !tabs.tabs.isEmpty)).flatMap { option, value in
            value.map { ["set-option", "-wq", "-t", windowID, option, $0, ";"] }
                ?? ["set-option", "-wqu", "-t", windowID, option, ";"]
        }.dropLast())
    }
}
