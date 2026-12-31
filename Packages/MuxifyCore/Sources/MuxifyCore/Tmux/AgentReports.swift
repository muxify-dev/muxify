import Foundation

/// What an Agent's hook wrote about one conversation, for an Agent whose hook does not know its Pane.
struct AgentReport: Decodable {
    let version: Int
    let conversation: String
    let status: String?
    let transcript: String?
    /// The background session of Claude Code that `conversation` runs in, and the Launcher that it reported.
    let job: String?
    let launcher: String?
    /// The hook event that set `status`.
    let event: String?
    /// When the last hook event came, in seconds since 1970, from Codex's hook.
    let at: Double?
    /// Codex's own reviewer decides on the last request (Auto-review), so no person must answer.
    let review: Bool?

    /// Empty for a Status that this version does not know.
    var statusMark: String { status.flatMap(AgentStatus.init(rawValue:))?.rawValue ?? "" }
}

/// The report files in `~/.local/state/muxify/<folder>` on the machine of the Panes. A snapshot carries each one in a
/// `D` line, and the Agent's own join gives it to a Pane.
enum AgentReports {
    /// Prints a `D` line for each report whose file name starts with one of `prefixes`, which are shell words.
    static func readScript(folder: String, prefixes: String) -> String {
        """
        directory="$HOME/.local/state/muxify/\(folder)"
        for prefix in \(prefixes); do
            for file in "$directory/$prefix"*.json; do
                [ -f "$file" ] || continue
                printf 'D\(Tmux.separator)'
                head -c 4096 "$file" 2>/dev/null | tr -d '\\n\\r'
                printf '\\n'
            done
        done
        """
    }

    /// The reports that this version can read. A conversation is a lowercase UUID, so it is safe in a path.
    static func parse(_ lines: [String]) -> [AgentReport] {
        lines.compactMap { line in
            guard let report = try? JSONDecoder().decode(AgentReport.self, from: Data(line.utf8)), report.version == 1,
                  UUID(uuidString: report.conversation) != nil,
                  report.conversation == report.conversation.lowercased() else { return nil }
            return report
        }
    }
}
