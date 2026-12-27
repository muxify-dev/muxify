import Foundation

/// What `extensions/install.sh --check` printed: one line per Agent. Parsed at the boundary, so the model works with
/// states and not with text. A line of another shape is ignored.
struct ExtensionCheckReport: Equatable {
    struct AgentLine: Equatable {
        enum State: Equatable {
            case current
            case outdated(parts: [String])
            case notInstalled
            case notFound
            case failed(reason: String)
        }

        var agent: String
        var state: State

        /// The Agent as a person names it.
        var displayName: String {
            switch agent {
            case "claude": "Claude Code"
            case "codex": "Codex"
            case "opencode": "OpenCode"
            case "pi": "Pi"
            default: agent
            }
        }

        /// What the Extensions Popover says beside the Agent; empty when the installer has no work for it.
        var detail: String {
            switch state {
            case .outdated(let parts): parts.joined(separator: ", ")
            case .notInstalled: "not installed"
            case .current, .notFound, .failed: ""
            }
        }

        /// The line as the installer prints it. "Not now" remembers these lines.
        var text: String {
            switch state {
            case .current: "\(agent): current"
            case .outdated(let parts): "\(agent): outdated (\(parts.joined(separator: ", ")))"
            case .notInstalled: "\(agent): not installed"
            case .notFound: "\(agent): not found"
            case .failed(let reason): "\(agent): failed (\(reason))"
            }
        }
    }

    var agents: [AgentLine]

    init(agents: [AgentLine]) { self.agents = agents }

    init(output: String) {
        agents = output.split(whereSeparator: \.isNewline).compactMap { Self.parse(String($0)) }
    }

    /// The Agents that the installer has work for: an Outdated Extension or a Missing Extension.
    var needingInstall: [AgentLine] {
        agents.filter {
            switch $0.state {
            case .outdated, .notInstalled: true
            case .current, .notFound, .failed: false
            }
        }
    }

    /// Those lines as one text, which says whether a later check found something other than an earlier one.
    var needingInstallLines: String { needingInstall.map(\.text).joined(separator: "\n") }

    /// Whether every Agent that needs the installer has no Extension at all, so there is nothing to update.
    var onlyMissing: Bool { !needingInstall.isEmpty && needingInstall.allSatisfy { $0.state == .notInstalled } }

    private static func parse(_ line: String) -> AgentLine? {
        guard let colon = line.range(of: ": "), !line.hasPrefix(" ") else { return nil }
        let agent = String(line[..<colon.lowerBound])
        let rest = String(line[colon.upperBound...])
        guard !agent.isEmpty, !agent.contains(" ") else { return nil }
        let state: AgentLine.State
        switch rest {
        case "current": state = .current
        case "not installed": state = .notInstalled
        case "not found": state = .notFound
        default:
            if let inside = parenthesized(rest, after: "outdated") {
                state = .outdated(parts: inside.components(separatedBy: ", ").filter { !$0.isEmpty })
            } else if let inside = parenthesized(rest, after: "failed") {
                state = .failed(reason: inside)
            } else {
                return nil
            }
        }
        return AgentLine(agent: agent, state: state)
    }

    private static func parenthesized(_ text: String, after word: String) -> String? {
        guard text.hasPrefix(word + " ("), text.hasSuffix(")") else { return nil }
        return String(text.dropFirst(word.count + 2).dropLast())
    }
}
