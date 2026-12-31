import MuxifyCore

/// A change of an Agent's Status as Diagnostics records it, so that a wrong Status can be traced to the hook event that
/// set it.
struct AgentStatusChange: Equatable {
    let text: String

    /// The changes of the Panes in both lists. A Pane that is new has no Status before to compare.
    static func list(from old: [TmuxPane], to new: [TmuxPane]) -> [AgentStatusChange] {
        let before = Dictionary(old.map { ($0.id, $0.agentStatus) }, uniquingKeysWith: { first, _ in first })
        return new.compactMap { pane in
            guard let was = before[pane.id], was != pane.agentStatus else { return nil }
            let named = { (status: String) in status.isEmpty ? "none" : status }
            let words = ["status:", pane.agent.isEmpty ? "agent" : pane.agent, pane.agentConversation.isEmpty ? pane.id : pane.agentConversation,
                         named(was), "→", named(pane.agentStatus)]
            return AgentStatusChange(text: (words + (pane.agentEvent.isEmpty ? [] : ["(\(pane.agentEvent))"])).joined(separator: " "))
        }
    }
}
