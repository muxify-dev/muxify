import MuxifyCore

/// The view that each Pane shows, kept in memory for the App Window (ADR 0111). Only a Pane that offers the Chat View has a
/// choice. Every other Pane has its Terminal View alone.
struct PaneViews: Equatable {
    private var choices: [String: ChatOrTerminal] = [:]

    /// The Chat View is on offer for a Pane where an Agent runs and names its conversation, in an Environment that can read it.
    static func offersChat(_ pane: TmuxPane, features: EnvironmentFeatures) -> Bool {
        features.contains(.conversation) && Agent.runs(in: pane) && !pane.agentConversation.isEmpty
            && AgentKind(rawValue: pane.agent) != nil
    }

    /// A Pane that offers the Chat View shows the view that the user last switched it to, and `opening` until the user does.
    func view(of pane: TmuxPane, features: EnvironmentFeatures, opening: ChatOrTerminal) -> ChatOrTerminal {
        Self.offersChat(pane, features: features) ? choices[pane.id] ?? opening : .terminal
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
