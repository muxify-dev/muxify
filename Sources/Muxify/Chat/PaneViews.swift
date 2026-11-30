import MuxifyCore

/// The view that each Pane shows, kept in memory for the App Window (ADR 0111). Only a Pane that offers the Chat View has a
/// choice. Every other Pane has its Terminal View alone.
struct PaneViews: Equatable {
    private var choices: [String: ChatOrTerminal] = [:]

    /// The Chat View is on offer for a Pane where Claude Code or Codex runs, in an Environment that can read its conversation.
    static func offersChat(_ pane: TmuxPane, features: EnvironmentFeatures) -> Bool {
        guard features.contains(.conversation), Agent.runs(in: pane), let kind = AgentKind(rawValue: pane.agent) else { return false }
        return kind == .claude || kind == .codex
    }

    /// A Pane that offers the Chat View opens in it, and stays in the view that the user last switched it to.
    func view(of pane: TmuxPane, features: EnvironmentFeatures) -> ChatOrTerminal {
        Self.offersChat(pane, features: features) ? choices[pane.id] ?? .chat : .terminal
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
