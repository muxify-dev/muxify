import Foundation

/// One background shell or Monitor that runs now, as the Host says it stands. The Conversation Feed's `tasks` item holds
/// all of them, and an app draws them as they are: it holds no rule of its own (ADR 0137).
public struct BackgroundTask: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case shell, monitor
    }

    /// Claude Code's id of the task.
    public let id: String
    /// The id of the sub-agent that started the task (`Subagent.thread`). Nil for a task of the Pane's Agent.
    public let owner: String?
    public let kind: Kind
    /// The call's `description` when it has one, else its command in a few words (`ToolSummary`).
    public let title: String

    public init(id: String, owner: String? = nil, kind: Kind, title: String) {
        self.id = id
        self.owner = owner
        self.kind = kind
        self.title = title
    }
}
