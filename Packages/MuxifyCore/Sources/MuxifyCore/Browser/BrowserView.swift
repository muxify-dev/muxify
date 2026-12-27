/// What a Window shows of its Browser, as its tmux Window options hold it (ADR 0003): `@muxify_active_tab` holds the
/// position of the active Tab, `@muxify_browser` the toggles (`off`: the Terminal, `on`: both, `only`: the Browser) and
/// `@muxify_maximize` the Maximized side.
public struct BrowserView: Hashable, Sendable {
    public var activeTab: Int
    public var layout: PanelLayout

    public init(activeTab: Int = 0, layout: PanelLayout = PanelLayout()) {
        self.activeTab = activeTab
        self.layout = layout
    }

    /// Reads the option values as tmux holds them.
    init(activeTabOption: String, shownOption: String, maximizeOption: String) {
        self.init(activeTab: Int(activeTabOption) ?? 0,
                  layout: PanelLayout(shown: Self.shownValues.first { $0.value == shownOption }?.key ?? .terminal,
                                      maximized: Self.maximizeValues.first { $0.value == maximizeOption }?.key))
    }

    private static let shownValues: [PanelLayout.Shown: String] = [.terminal: "off", .both: "on", .browser: "only"]
    private static let maximizeValues: [PanelLayout.Side: String] = [.terminal: "terminal", .browser: "browser"]

    /// The value of each option; nil removes the option. A Window with no Tab has no active Tab.
    func optionValues(hasTabs: Bool) -> [(option: String, value: String?)] {
        [(Tmux.activeTabOption, hasTabs ? String(activeTab) : nil),
         (Tmux.shownOption, layout.shown == .terminal ? nil : Self.shownValues[layout.shown]),
         (Tmux.maximizeOption, layout.maximized.flatMap { Self.maximizeValues[$0] })]
    }
}
