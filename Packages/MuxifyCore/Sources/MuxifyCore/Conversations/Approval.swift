import Foundation

/// A question that an Agent asks before it goes on, which a Chat View can answer: a tool permission, a question or a plan
/// (ADR 0110). The waiting hook of the Agent's Extension owns it (ADR 0112); a Chat Adapter makes this from the hook's
/// payload, for the `approval` item of the Conversation Feed.
public struct Approval: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case tool, question, plan
    }

    /// Whether the Agent's terminal still takes an answer while a Chat View holds the Approval.
    public enum Terminal: String, Codable, Sendable {
        case live, blocked
    }

    /// One answer that the user can pick.
    public struct Option: Equatable, Sendable, Codable {
        public enum Style: String, Codable, Sendable {
            case primary, normal, destructive
        }

        public var id: String
        public var label: String
        public var style: Style
        /// The option opens a text field, and its text goes with the answer.
        public var takesText: Bool
        /// The option needs a second tap.
        public var confirm: Bool
        /// The option gives the Approval back to the terminal: the hook returns no decision.
        public var toTerminal: Bool
        /// What the option changes past this one answer, one line each in plain words, such as the settings that "Always
        /// allow…" writes. The Chat Adapter writes them, so every client shows the same words.
        public var effects: [String]
        /// What the option means, in the Agent's words, under its label: an `AskUserQuestion` option's description. Empty
        /// when the Agent gave none.
        public var description: String

        public init(id: String, label: String, style: Style = .normal, takesText: Bool = false, confirm: Bool = false, toTerminal: Bool = false,
                    effects: [String] = [], description: String = "") {
            self.id = id
            self.label = label
            self.style = style
            self.takesText = takesText
            self.confirm = confirm
            self.toTerminal = toTerminal
            self.effects = effects
            self.description = description
        }

        private enum CodingKeys: String, CodingKey {
            case id, label, style, confirm, effects, description
            case takesText = "takes_text"
            case toTerminal = "to_terminal"
        }

        /// `effects` and `description` are left out when there are none, so a client from before them reads the same Option.
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(id: try values.decode(String.self, forKey: .id), label: try values.decode(String.self, forKey: .label),
                      style: try values.decode(Style.self, forKey: .style), takesText: try values.decode(Bool.self, forKey: .takesText),
                      confirm: try values.decode(Bool.self, forKey: .confirm), toTerminal: try values.decode(Bool.self, forKey: .toTerminal),
                      effects: try values.decodeIfPresent([String].self, forKey: .effects) ?? [],
                      description: try values.decodeIfPresent(String.self, forKey: .description) ?? "")
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(label, forKey: .label)
            try values.encode(style, forKey: .style)
            try values.encode(takesText, forKey: .takesText)
            try values.encode(confirm, forKey: .confirm)
            try values.encode(toTerminal, forKey: .toTerminal)
            if !effects.isEmpty { try values.encode(effects, forKey: .effects) }
            if !description.isEmpty { try values.encode(description, forKey: .description) }
        }
    }

    /// One question of a `question` Approval.
    public struct Question: Equatable, Sendable, Codable {
        public var id: String
        public var text: String
        public var options: [Option]
        public var multi: Bool
        /// The question takes a typed answer, "Other…", in `ApprovalAnswer.other`.
        public var other: Bool

        public init(id: String, text: String, options: [Option], multi: Bool, other: Bool) {
            self.id = id
            self.text = text
            self.options = options
            self.multi = multi
            self.other = other
        }
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var body: String
    /// The tool call that the Approval is for, when the Transcript shows it: its result closes the Approval.
    public var call: String?
    /// The sub-agent that asks, nil for the Agent of the Pane.
    public var thread: ThreadRef?
    public var terminal: Terminal
    public var options: [Option]
    public var questions: [Question]

    public init(id: String, kind: Kind, title: String, body: String, call: String? = nil, thread: ThreadRef? = nil, terminal: Terminal,
                options: [Option], questions: [Question] = []) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.call = call
        self.thread = thread
        self.terminal = terminal
        self.options = options
        self.questions = questions
    }
}

/// How an Approval closed: an answer from a Chat View, the terminal (an answer there, or the hook gave it back), the hook's
/// timeout, or the hook was stopped.
public struct ApprovalClosed: Equatable, Sendable, Codable {
    public enum By: String, Codable, Sendable {
        case chat, terminal, timeout, interrupt
    }

    public var id: String
    public var by: By

    public init(id: String, by: By) {
        self.id = id
        self.by = by
    }
}

/// `answer`: a client's answer to an Approval. The first answer wins; `request` makes a resend apply once.
public struct ApprovalAnswer: Equatable, Sendable {
    public var request: RequestID?
    public var approval: String
    /// Nil only with `answers`, for a question.
    public var option: String?
    /// For a question: the option ids that the user picked, by question id.
    public var answers: [String: [String]]?
    /// For a question that takes `other`: the text that the user typed, by question id.
    public var other: [String: String]?
    /// The text of an option that `takesText`.
    public var text: String?

    public init(request: RequestID?, approval: String, option: String?, answers: [String: [String]]? = nil, other: [String: String]? = nil,
                text: String? = nil) {
        self.request = request
        self.approval = approval
        self.option = option
        self.answers = answers
        self.other = other
        self.text = text
    }
}

/// The answer to `answer`: nil `refusal` when this answer won.
public struct ApprovalAnswerResult: Equatable, Sendable {
    public enum Refusal: String, Codable, Sendable {
        /// Another answer won.
        case answered
        /// The Approval closed another way.
        case stale
        /// No such Approval.
        case unknown
    }

    public var refusal: Refusal?

    public init(refusal: Refusal? = nil) { self.refusal = refusal }

    public static let won = ApprovalAnswerResult()
}

extension PendingRequest {
    /// The Request of an `answer`: one Approval, whatever the option. The hook writes its row when the answer wins, and a
    /// Host Server reads it for a resend.
    public init(answer request: RequestID, approval: String) {
        id = request
        verb = "answer"
        arguments = #"{"approval":"# + (String(data: (try? JSONEncoder().encode(approval)) ?? Data(), encoding: .utf8) ?? "\"\"") + "}"
    }
}

extension PendingRequest {
    /// The Request of a `say`: this text for this conversation. Another conversation or text under the same id is a clash.
    public init(say request: RequestID, conversation: String, text: String) {
        self.init(id: request, verb: "say", words: [conversation, text], callerPane: nil, workingDirectory: "")
    }
}

/// What the hook does with an answer that a Chat Adapter read: prints the Agent's decision JSON, or returns none, which
/// gives the Approval back to the terminal.
public enum ApprovalDecision: Equatable, Sendable {
    case decide(String)
    case toTerminal
}
