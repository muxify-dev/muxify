import Foundation

/// The full command line of the program that runs in each Pane, such as `npm run dev` where tmux says only `node`, and
/// the pid that leads the Pane's foreground. Topic memory records the line, so Reopen can type it again, and the pid
/// tells whether a Pane's Resume Command still belongs to the program that runs there. The Pane's foreground group also
/// tells whether an Agent starts there (`AgentStart`).
public struct PaneCommandLines: Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        /// The Pane's `pane_current_command` when `line` was read. Another program in the Pane makes `line` stale.
        let command: String
        /// Empty when `ps` gave no line, so a Pane that has none does not run `ps` again on each read.
        let line: String
        /// The foreground leader's pid. Nil from a Host older than the Resume Command.
        var pid: String?
        /// The Agent that the Pane's foreground group runs, with when this Host first saw it. Nil from a Host older than
        /// the Agent Phase, and for a program that is no Agent session.
        var agent: AgentStart?
    }

    /// Runs on the Environment's machine. A terminal's foreground process group is the one whose id is the terminal's
    /// `tpgid`, and its leader is the one row with `pid == tpgid`.
    public static let script = "ps -ww -A" + columns
    private static let columns = " -o pid=,pgid=,tpgid=,tty=,args="

    /// `script` for one process.
    static func script(of pid: Int32) -> String { "ps -ww -p \(pid)" + columns }

    /// The terminals whose processes `reading(for:output:)` needs.
    public static func terminals(of snapshot: TmuxSnapshot) -> [String] { programPanes(snapshot).map(\.tty) }

    /// The name that `ps` gives to the terminal at the path `tty`.
    private static func name(of tty: String) -> String {
        tty.hasPrefix("/dev/") ? String(tty.dropFirst(5)) : tty
    }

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

    /// The command lines for `snapshot`. They are kept while each program Pane runs the program of the last read, so
    /// `ps` runs only when such a Pane starts another program, or a program writes a pid that the last read did not see,
    /// such as one that restarted under the same name. `ps` gives the output of `script`, `now` is the Host's clock. A
    /// Pane that keeps its program keeps the time that this Host first saw its Agent.
    public func updating(for snapshot: TmuxSnapshot, now: Date = Date(), ps: () -> String?) -> PaneCommandLines {
        kept(for: snapshot) ?? reading(for: snapshot, output: ps(), now: now)
    }

    /// The command lines for `snapshot` without `ps`, or nil when a program Pane needs `ps` (see `updating`).
    public func kept(for snapshot: TmuxSnapshot) -> PaneCommandLines? {
        var kept = PaneCommandLines()
        for pane in Self.programPanes(snapshot) {
            guard let entry = entries[pane.id], entry.command == pane.command,
                  pane.resumePID.isEmpty || entry.pid == pane.resumePID else { return nil }
            kept.entries[pane.id] = entry
        }
        return kept
    }

    /// The command lines for `snapshot` from `output`, the output of `script` that ran after `snapshot` was read.
    public func reading(for snapshot: TmuxSnapshot, output: String?, now: Date = Date()) -> PaneCommandLines {
        read(Self.programPanes(snapshot), output, now: now)
    }

    /// What a close of a Pane would stop.
    enum Work: Equatable {
        /// Only shells that read what the user types.
        case idle
        /// The command line of a program, in the foreground, in the background or stopped with Ctrl-Z.
        case program(String)
        /// No process leads the terminal's foreground, as when `ps` failed.
        case unknown
    }

    /// The work on the terminal `tty`, from its `PaneProcesses.rows`. The foreground's program comes before a job.
    static func work(on tty: String, in output: String) -> Work {
        let name = name(of: tty)
        var leader: String?, others: [String] = []
        for row in output.split(separator: "\n") {
            let fields = row.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard fields.count == 5, fields[3] == name else { continue }
            let line = fields[4].trimmingCharacters(in: .whitespaces)
            if fields[0] == fields[2] { leader = line } else { others.append(line) }
        }
        guard let leader else { return .unknown }
        return ([leader] + others).first { !isInteractiveShell($0) }.map(Work.program) ?? .idle
    }

    /// True for a shell that reads what the user types, such as `-zsh` or `/bin/bash --norc`. `bash deploy.sh` and
    /// `sh -c 'make'` run a program, although tmux names them `bash` and `sh`.
    private static func isInteractiveShell(_ line: String) -> Bool {
        let words = line.split(separator: " ")
        guard let first = words.first else { return false }
        let name = first.split(separator: "/").last.map(String.init) ?? ""
        return Tmux.shellNames.contains(name.hasPrefix("-") ? String(name.dropFirst()) : name)
            && words.dropFirst().allSatisfy { $0.hasPrefix("-") }
    }

    private static func programPanes(_ snapshot: TmuxSnapshot) -> [TmuxPane] {
        snapshot.panes.filter { !$0.tty.isEmpty && !Tmux.shellNames.contains($0.command) }
    }

    /// Sets `agentStart` of each Pane in `snapshot`: from the Agent that this read found in the Pane's foreground, else
    /// from the Agent that Muxify typed (`agentStarting`) while it is younger than `AgentStart.optionLifetime`, else
    /// nil. A typed start has no process in the first moments, and it ends by age, so a command that failed does not
    /// leave the Pane starting.
    public func apply(to snapshot: inout TmuxSnapshot, now: Date = Date()) {
        let seconds = Int(now.timeIntervalSince1970)
        for index in snapshot.panes.indices {
            let pane = snapshot.panes[index]
            let found = entries[pane.id].flatMap { $0.command == pane.command ? $0.agent : nil }
            // The bound below zero is for a clock that is behind the Host's, which wrote `since`.
            let typed = AgentStart(option: pane.agentStarting).flatMap { abs(seconds - $0.since) < AgentStart.optionLifetime ? $0 : nil }
            snapshot.panes[index].agentStart = found ?? typed
        }
    }

    private func read(_ panes: [TmuxPane], _ output: String?, now: Date) -> PaneCommandLines {
        // Each terminal's foreground group: the leader's command line, then the others' in the order of `ps`.
        var groups: [String: (pid: String, lines: [String])] = [:]
        for row in (output ?? "").split(separator: "\n") {
            let fields = row.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard fields.count == 5, fields[1] == fields[2] else { continue }
            let line = fields[4].trimmingCharacters(in: .whitespaces)
            let tty = String(fields[3])
            if fields[0] == fields[2] {
                groups[tty] = (String(fields[0]), [line] + (groups[tty]?.lines ?? []))
            } else {
                groups[tty, default: ("", [])].lines.append(line)
            }
        }
        let seconds = Int(now.timeIntervalSince1970)
        var lines = PaneCommandLines()
        for pane in panes {
            let tty = pane.tty.hasPrefix("/dev/") ? String(pane.tty.dropFirst(5)) : pane.tty
            let group = groups[tty].flatMap { $0.pid.isEmpty ? nil : $0 }
            let first = entries[pane.id].flatMap { $0.command == pane.command ? $0.agent?.since : nil }
            lines.entries[pane.id] = Entry(command: pane.command, line: group?.lines.first ?? "", pid: group?.pid,
                                           agent: group.flatMap { AgentStart.read(foreground: $0.lines, since: first ?? seconds) })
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
