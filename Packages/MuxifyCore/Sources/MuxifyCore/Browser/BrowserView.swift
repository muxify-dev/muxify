import Foundation

/// What a Window shows of its Browser, as its tmux Window options hold it (ADR 0003): `@muxify_active_tab` holds the
/// position of the active Tab and `@muxify_active_tab_id` its id, which stays right when another client closes a Tab before it,
/// `@muxify_browser` the toggles (`off`: the Terminal, `on`: both, `only`: the Browser) and
/// `@muxify_maximize` the Maximized side.
public struct BrowserView: Hashable, Sendable {
    public var activeTab: UUID?
    public var layout: PanelLayout

    public init(activeTab: UUID? = nil, layout: PanelLayout = PanelLayout()) {
        self.activeTab = activeTab
        self.layout = layout
    }

    /// Reads the option values as tmux holds them.
    init(tabs: WindowTabs, activeTabOption: String, activeTabIDOption: String, shownOption: String, maximizeOption: String) {
        self.init(activeTab: UUID(uuidString: activeTabIDOption).flatMap { tabs[$0]?.id } ?? tabs.id(at: Int(activeTabOption) ?? 0),
                  layout: PanelLayout(shown: Self.shownValues.first { $0.value == shownOption }?.key ?? .terminal,
                                      maximized: Self.maximizeValues.first { $0.value == maximizeOption }?.key))
    }

    private static let shownValues: [PanelLayout.Shown: String] = [.terminal: "off", .both: "on", .browser: "only"]
    private static let maximizeValues: [PanelLayout.Side: String] = [.terminal: "terminal", .browser: "browser"]

    /// The value of each option; nil removes the option. A Window with no Tab has no active Tab.
    func optionValues(tabs: WindowTabs) -> [(option: String, value: String?)] {
        [(Tmux.activeTabOption, tabs.tabs.isEmpty ? nil : String(tabs.position(of: activeTab))),
         (Tmux.activeTabIDOption, activeTab.flatMap { tabs[$0]?.id.uuidString }),
         (Tmux.shownOption, layout.shown == .terminal ? nil : Self.shownValues[layout.shown]),
         (Tmux.maximizeOption, layout.maximized.flatMap { Self.maximizeValues[$0] })]
    }
}

extension WindowTabs {
    /// The Tab at `position`, else the nearest one.
    func id(at position: Int) -> UUID? {
        tabs.isEmpty ? nil : tabs[min(max(position, 0), tabs.count - 1)].id
    }

    /// 0 for a Tab that is not there.
    func position(of id: UUID?) -> Int { tabs.firstIndex { $0.id == id } ?? 0 }
}
