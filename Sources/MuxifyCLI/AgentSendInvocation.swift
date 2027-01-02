import Foundation
import MuxifyCore

/// One `muxify agent send` command line. It types a message into the Agent's Pane and submits it, as the Chat View does:
/// a bracketed paste, a pause, then Enter. It works with Muxify off, and types nothing where the text would not be the
/// Agent's next message, or not the whole of it: Enter also submits a draft that the user left in the prompt. Status 1 means that the Pane got nothing, and 3 that it got the text without Enter.
struct AgentSendInvocation: Equatable {
    var pane: PaneID
    /// The conversation that the message is for. Nil sends to the one that the Agent has now.
    var conversation: String?
    var text: String
    var output: RequestInvocation.Output
}

extension AgentSendInvocation {
    /// An Agent can take an Enter that comes with the paste as part of it. The Chat View and the phone wait as long.
    private static let enterDelay = Duration.milliseconds(150)

    init(_ parsed: ParsedArguments) throws {
        guard parsed.operands.count == 1, let word = parsed.operands.first, let words = parsed.command else { throw CLIError.usage }
        guard let pane = PaneID(rawValue: word) else { throw CLIError("agent send takes a tmux Pane id, e.g. %3", exitCode: 2) }
        let conversation = try parsed.value("--conversation")
        guard conversation != "" else { throw CLIError("--conversation takes the conversation id that agent list --json prints", exitCode: 2) }
        let text = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        // The paste drops control characters, and a bare Enter could accept what the Agent suggests.
        guard text.unicodeScalars.contains(where: { !CharacterSet.controlCharacters.contains($0) }) else {
            throw CLIError("agent send takes the text after --", exitCode: 2)
        }
        self.init(pane: pane, conversation: conversation, text: text, output: parsed.output)
    }

    func run() async throws {
        let server = TmuxServer.local
        let executor = ViewCommandExecutor(server: server)
        let agent = try agent(in: try server.snapshot(), having: conversation)
        do {
            switch try prompt(of: agent, on: server) {
            case .empty: break
            case .text: throw CLIError("The prompt in Pane \(pane.rawValue) holds a draft, and Enter would submit it too.")
            case .unreadable:
                throw CLIError("Muxify cannot find the empty prompt of \(agent.kind.displayName) in Pane \(pane.rawValue), so the text could go "
                               + "into a draft.")
            }
            try leaveMode(on: server)
            try executor.run(.paste(pane: pane.rawValue, text: text))
        } catch {
            throw CLIError("Not sent: \(Self.reason(error))")
        }
        do {
            try await Task.sleep(for: Self.enterDelay)
            // Asked again: a dialog can open in the pause, and Enter would answer it.
            _ = try self.agent(in: try server.snapshot(), having: conversation ?? agent.conversation)
            // The user can type in the pause too.
            guard try !prompt(of: agent, on: server).holdsMore(than: text) else {
                throw CLIError("The prompt in Pane \(pane.rawValue) also holds a draft.")
            }
            try leaveMode(on: server)
            try executor.run(.sendKeys(target: pane.rawValue, keys: ["Enter"], literal: false, client: nil))
        } catch {
            throw CLIError("Enter not sent: \(Self.reason(error)) The text is in the Agent's prompt.", exitCode: 3)
        }
        if output == .json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(Sent(paneID: pane.rawValue, agent: agent)), as: UTF8.self))
        }
    }

    /// The Agent that takes the message, or the reason why it must not get it.
    private func agent(in snapshot: TmuxSnapshot, having conversation: String?) throws -> PaneSummary.AgentState {
        let id = pane.rawValue
        guard let pane = snapshot.panes.first(where: { $0.id == id }) else { throw CLIError("No tmux Pane \(id).") }
        guard let agent = PaneSummary(pane).agent else { throw CLIError("No Agent runs in Pane \(id).") }
        switch pane.agentSendOff {
        case .agentList?: throw CLIError("\(ConversationFeed.agentListShows) in Pane \(id), where a message starts another session.")
        case .unknownConversation?: throw CLIError("Muxify cannot tell which conversation Pane \(id) shows.")
        case nil: break
        }
        if let conversation, agent.conversation != conversation {
            throw CLIError("The Agent in Pane \(id) has " + (agent.conversation.map { "conversation \($0)" } ?? "no conversation id yet")
                           + ", not \(conversation).")
        }
        guard agent.status != .blocked else {
            throw CLIError("The Agent in Pane \(id) is blocked: it asks for an answer in its terminal, and the text would go there.")
        }
        return agent
    }

    private func prompt(of agent: PaneSummary.AgentState, on server: TmuxServer) throws -> AgentPrompt {
        AgentPrompt(try server.run(AgentPrompt.arguments(for: pane)), of: agent.kind)
    }

    /// Leaves copy mode, or another mode of tmux: a mode takes the keys, and the program gets no paste.
    private func leaveMode(on server: TmuxServer) throws {
        let mode = try server.run(["copy-mode", "-q", "-t", pane.rawValue, ";",
                                   "display-message", "-p", "-t", pane.rawValue, "#{pane_in_mode}"])
        guard mode.trimmingCharacters(in: .whitespacesAndNewlines) == "0" else {
            throw CLIError("Pane \(pane.rawValue) stays in a tmux mode.")
        }
    }

    private static func reason(_ error: Error) -> String {
        if let error = error as? CLIError { return error.localizedDescription }
        return "\((error as? LocalizedError)?.errorDescription ?? String(describing: error))."
    }
}

/// The `--json` form of a sent message: where it went.
private struct Sent: Encodable {
    let paneID: String
    let agent: PaneSummary.AgentState

    private enum CodingKeys: String, CodingKey { case paneID = "pane_id", agent }
}
