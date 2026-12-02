import MuxifyCore

/// The view that each Pane shows, kept in memory for the App Window (ADR 0111). Only a Pane that offers the Chat View has a
/// choice. Every other Pane has its Terminal View alone.
struct PaneViews: Equatable {
    private var choices: [String: ChatOrTerminal] = [:]

    /// The Chat View is on offer for a Pane where an Agent runs and names its conversation, in an Environment that can read it.
    /// An Agent that is not built in brings its own Chat Adapter, so the Environment's Config must name its command.
    static func offersChat(_ pane: TmuxPane, features: EnvironmentFeatures, config: Config = Config()) -> Bool {
        guard features.contains(.conversation), Agent.runs(in: pane), !pane.agentConversation.isEmpty,
              let kind = AgentKind(rawValue: pane.agent) else { return false }
        switch kind {
        case .claude, .codex, .opencode, .pi: return true
        case .named: return config.adapterCommand(for: kind) != nil
        }
    }

    /// A Pane that offers the Chat View shows the view that the user last switched it to, and `opening` until the user does.
    func view(of pane: TmuxPane, features: EnvironmentFeatures, config: Config = Config(), opening: ChatOrTerminal) -> ChatOrTerminal {
        Self.offersChat(pane, features: features, config: config) ? choices[pane.id] ?? opening : .terminal
    }

    mutating func switchView(of pane: TmuxPane, to view: ChatOrTerminal) {
        choices[pane.id] = view
    }

    /// Forgets the Panes that are gone, so a new Pane that gets a used id starts in the default view.
    mutating func keep(only paneIDs: Set<String>) {
        choices = choices.filter { paneIDs.contains($0.key) }
    }

    mutating func removeAll() {
        choices.removeAll()
    }
}
