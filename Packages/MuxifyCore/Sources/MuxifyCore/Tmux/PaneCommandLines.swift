import Foundation

/// The full command line of the program that runs in each Topic Pane, such as `npm run dev` where tmux says only
/// `node`, and the pid that leads the Pane's foreground. Topic memory records the line, so Reopen can type it again,
/// and the pid tells whether a Pane's Resume Command still belongs to the program that runs there.
public struct PaneCommandLines: Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        /// The Pane's `pane_current_command` when `line` was read. Another program in the Pane makes `line` stale.
        let command: String
        /// Empty when `ps` gave no line, so a Pane that has none does not run `ps` again on each read.
        let line: String
        /// The foreground leader's pid. Nil from a Host older than the Resume Command.
        var pid: String?
    }

    /// Runs on the Environment's machine. In each Pane's foreground process group, the leader's pid is the
    /// terminal's foreground group id, so one row of each terminal has `pid == tpgid`.
    public static let script = "ps -ww -A -o pid=,tpgid=,tty=,args="

    private var entries: [String: Entry] = [:]

    public init() {}

    /// The command line of the program in `pane`, when it runs one that is not a shell.
    public subscript(pane: TmuxPane) -> String? {
        entries[pane.id].flatMap { $0.command == pane.command && !$0.line.isEmpty ? $0.line : nil }
    }

    /// The Resume Command of `pane`, when the process that wrote it still leads the Pane's foreground.
    /// A crashed program can leave it on the Pane, and the next program must not get it.
    public func resumeCommand(of pane: TmuxPane) -> String? {
        guard !pane.resumeCommand.isEmpty, !pane.resumePID.isEmpty, let entry = entries[pane.id],
              entry.command == pane.command, entry.pid == pane.resumePID else { return nil }
        return pane.resumeCommand
    }

    /// These command lines and `other`'s, such as every Session's put together again.
    public func merging(_ other: PaneCommandLines) -> PaneCommandLines {
        var lines = self
        lines.entries.merge(other.entries) { _, theirs in theirs }
        return lines
    }

    /// The command lines of the Panes in `paneIDs` only, such as one Session's.
    public func only(_ paneIDs: Set<String>) -> PaneCommandLines {
        var lines = PaneCommandLines()
        lines.entries = entries.filter { paneIDs.contains($0.key) }
        return lines
    }

    /// The command lines for `snapshot`. They are kept while each program Pane of a Topic runs the program of the
    /// last read, so `ps` runs only when such a Pane starts another program, or a program writes a pid that the last
    /// read did not see, such as one that restarted under the same name. `ps` gives the output of `script`.
    public func updating(for snapshot: TmuxSnapshot, ps: () -> String?) -> PaneCommandLines {
        let topicWindows = Set(snapshot.windows.filter { $0.topicID != nil }.map(\.id))
        let panes = snapshot.panes.filter {
            topicWindows.contains($0.windowID) && !$0.tty.isEmpty && !Tmux.shellNames.contains($0.command)
        }
        var kept = PaneCommandLines()
        for pane in panes {
            guard let entry = entries[pane.id], entry.command == pane.command,
                  pane.resumePID.isEmpty || entry.pid == pane.resumePID else { return Self.read(panes, ps()) }
            kept.entries[pane.id] = entry
        }
        return kept
    }

    private static func read(_ panes: [TmuxPane], _ output: String?) -> PaneCommandLines {
        var leaders: [String: (pid: String, line: String)] = [:]
        for row in (output ?? "").split(separator: "\n") {
            let fields = row.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, fields[0] == fields[1] else { continue }
            leaders[String(fields[2])] = (String(fields[0]), fields[3].trimmingCharacters(in: .whitespaces))
        }
        var lines = PaneCommandLines()
        for pane in panes {
            let tty = pane.tty.hasPrefix("/dev/") ? String(pane.tty.dropFirst(5)) : pane.tty
            lines.entries[pane.id] = Entry(command: pane.command, line: leaders[tty]?.line ?? "", pid: leaders[tty]?.pid)
        }
        return lines
    }
}

/// On the wire, by Pane id: `{"%3": {"command": "node", "line": "npm run dev", "pid": "41"}}`.
extension PaneCommandLines: Codable {
    public init(from decoder: Decoder) throws {
        entries = try decoder.singleValueContainer().decode([String: Entry].self)
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(entries)
    }
}
