import MuxifyCore

/// The view that each Pane shows, kept in memory for the App Window (ADR 0111). Only a Pane that offers the Chat View has a
/// choice. Every other Pane has its Terminal View alone.
struct PaneViews: Equatable {
    private var choices: [String: ChatOrTerminal] = [:]

    /// What the Chat View is on offer for: the Agent that starts or runs in the Pane, in an Environment that can read
    /// conversations (ADR 0129). `.none` offers nothing, so the Pane has its Terminal View alone.
    static func offer(for pane: TmuxPane, features: EnvironmentFeatures) -> AgentPhase {
        features.contains(.conversation) ? pane.chatPhase : .none
    }

    /// A Pane that offers the Chat View shows the view that the user last switched it to, and `opening` until the user does.
    func view(of pane: TmuxPane, features: EnvironmentFeatures, opening: ChatOrTerminal) -> ChatOrTerminal {
        Self.offer(for: pane, features: features) == .none ? .terminal : choices[pane.id] ?? opening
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
