import Foundation

/// Joins a Pane to the background session of Claude Code that it shows, and to what that session's hook reported.
///
/// A background session (a "job") runs under Claude Code's daemon, outside tmux, so its hook has no Pane to mark. It
/// writes a report by job instead. Claude Code's own files and `ps` say which job a Pane shows. Those files have no
/// documentation, so this is the only place that knows them (ADR 0148).
enum ClaudeJobs {
    /// What one Pane shows.
    enum Shown: Equatable {
        /// No job: the Pane's marks are right.
        case own
        case job(String)
    }

    // MARK: - Reading

    /// Prints a `J` line for each fact, on the machine of the Panes. It takes config folders on stdin, one on each line,
    /// and always reads `~/.claude`. Without a process that shows or moved a job, it reads no more than two folders.
    static let readScript = """
    reports="$HOME/.local/state/muxify/claude"
    printf 'J\(s)reports\(s)%s\\n' "$reports"
    { printf '%s\\n' "$HOME/.claude"; cat; } | sort -u | while IFS= read -r config; do
        cd "$config" 2>/dev/null || continue
        printf 'J\(s)config\(s)%s\\n' "$config"
        parked=$(grep -hs '"parkedJobId":"' sessions/*.json)
        attached=$(grep -hs '"pid":' daemon/attach-journal/*.json)
        [ -n "$parked$attached" ] || continue
        jobs=$(grep -hs '"kind":"bg"' sessions/*.json | grep -v '"spare":true')
        pids=$(printf '%s\\n' "$parked" "$attached" | sed -n 's/.*"pid":\\([0-9][0-9]*\\).*/\\1/p' | sort -u | paste -sd , -)
        ps -ww -o pid=,tty=,args= -p "$pids" 2>/dev/null | sed 's/^/J\(s)process\(s)/'
        printf '%s\\n' "$parked" "$jobs" | sed -n 's/^{/J\(s)session\(s){/p'
        printf '%s\\n' "$attached" | sed -n 's/^{/J\(s)attached\(s){/p'
        ids=$(printf '%s\\n' "$parked" "$jobs" |
            sed -n -e 's/.*"jobId":"\\([0-9a-f]*\\)".*/\\1/p' -e 's/.*"parkedJobId":"\\([0-9a-f]*\\)".*/\\1/p' | sort -u)
        set --
        for id in $ids; do set -- "$@" "$reports/$id.json"; done
        grep -hs '"job":"' "$@" /dev/null | sed 's/^/J\(s)report\(s)/'
        set --
        for id in $ids; do set -- "$@" "jobs/$id/state.json"; done
        grep -Hos '"linkScanPath": *"[^"]*"' "$@" /dev/null |
            sed -n 's/^jobs\\/\\([0-9a-f]*\\)\\/state.json:"linkScanPath": *"\\(.*\\)"$/J\(s)transcript\(s)\\1\(s)\\2/p'
    done
    """
    private static let s = Tmux.separator

    /// The config folders of the Claude Code Panes, or nil when no Pane can show a job. A Pane that runs `claude attach`
    /// has no marks, and tmux names its command by Claude Code's version.
    static func configFolders(in snapshot: TmuxSnapshot) -> [String]? {
        let panes = snapshot.panes.filter(isCandidate)
        guard !panes.isEmpty else { return nil }
        return Array(Set(panes.compactMap { pane in
            pane.agentTranscript.range(of: "/projects/").map { String(pane.agentTranscript[..<$0.lowerBound]) }
        })).sorted()
    }

    private static func isCandidate(_ pane: TmuxPane) -> Bool {
        guard !Tmux.shellNames.contains(pane.command) else { return false }
        return pane.agent == AgentKind.claude.rawValue || pane.command == "claude"
            || pane.command.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    /// What `readScript` printed.
    struct Files {
        struct Process: Equatable {
            let pid: Int32
            let tty: String
            /// The job of `claude attach <job>`. Claude Code also turns `claude --resume` of a running job into it.
            let attach: String?
        }

        /// `sessions/<pid>.json`: a program in a terminal (`kind` is not `bg`), or a job.
        struct Session: Decodable {
            let pid: Int32
            let sessionId: String
            var kind: String?
            var jobId: String?
        }

        var processes: [Process] = []
        /// The jobs that run, by job.
        var jobs: [String: Session] = [:]
        var reports: [String: AgentReport] = [:]
        /// The last Transcript of a job, also after it stopped.
        var transcripts: [String: String] = [:]
        /// Paths whose change can change the answer.
        var folders: [String] = []
        var sessionPaths: [String: String] = [:]
        var reportsFolder = ""

        init(_ lines: [String]) {
            var config = ""
            func decode<T: Decodable>(_ text: String) -> T? { try? JSONDecoder().decode(T.self, from: Data(text.utf8)) }
            for line in lines {
                let parts = line.components(separatedBy: s)
                guard parts.count >= 2 else { continue }
                let rest = parts.dropFirst().joined(separator: s)
                switch parts[0] {
                case "reports": reportsFolder = rest
                case "config":
                    config = rest
                    folders.append(config + "/daemon/attach-journal")
                case "process":
                    let words = rest.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
                    guard words.count >= 3, let pid = Int32(words[0]) else { continue }
                    processes.append(Process(pid: pid, tty: words[1],
                                             attach: words.count >= 5 && words[3] == "attach" ? String(words[4].prefix(8)) : nil))
                case "session":
                    guard let session: Session = decode(rest), session.kind == "bg", let job = session.jobId else { continue }
                    jobs[job] = session
                    sessionPaths[job] = config + "/sessions/\(session.pid).json"
                case "transcript" where parts.count == 3: transcripts[parts[1]] = parts[2]
                case "report":
                    if let report = AgentReports.parse([rest]).first, let job = report.job { reports[job] = report }
                default: continue
                }
            }
        }

        /// The conversation that `job` runs now, or ran last. `/clear` gives a job another conversation.
        func conversation(of job: String) -> (id: String, transcript: String)? {
            let last = transcripts[job]
            let id = jobs[job]?.sessionId ?? last.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                ?? reports[job]?.conversation
            guard let id, UUID(uuidString: id) != nil else { return nil }
            let paths = [report(of: job, conversation: id)?.transcript, last].compactMap { $0 }
            return (id, paths.first { $0.hasSuffix("/\(id).jsonl") } ?? "")
        }

        /// The report of `job`, unless it is still about an earlier conversation.
        func report(of job: String, conversation: String) -> AgentReport? {
            reports[job].flatMap { $0.conversation == conversation ? $0 : nil }
        }
    }

    // MARK: - The join

    static func shown(in pane: TmuxPane, files: Files) -> Shown {
        let tty = PaneCommandLines.name(of: pane.tty)
        guard isCandidate(pane), let process = files.processes.first(where: { $0.tty == tty }) else { return .own }
        if let job = process.attach { return .job(job) }
        return .own
    }

    /// Gives each Pane the conversation, Transcript and Status of the job that it shows, as if the job's hook had marked
    /// it. A Pane keeps its own Launcher: the daemon starts every job with the environment of its own first start.
    static func apply(_ files: Files, to snapshot: inout TmuxSnapshot) {
        var paths = files.folders
        for index in snapshot.panes.indices {
            guard case .job(let job) = shown(in: snapshot.panes[index], files: files) else { continue }
            paths += [files.sessionPaths[job], files.reportsFolder + "/\(job).json"].compactMap { $0 }
            guard let conversation = files.conversation(of: job) else { continue }
            let report = files.report(of: job, conversation: conversation.id)
            snapshot.panes[index].agent = AgentKind.claude.rawValue
            snapshot.panes[index].agentStatus = report?.statusMark ?? ""
            snapshot.panes[index].agentConversation = conversation.id
            snapshot.panes[index].agentTranscript = conversation.transcript
            if snapshot.panes[index].agentLauncher.isEmpty { snapshot.panes[index].agentLauncher = report?.launcher ?? "" }
            let pane = snapshot.panes[index]
            for window in snapshot.windows.indices where snapshot.windows[window].activePaneID == pane.id {
                snapshot.windows[window].agent = pane.agent
            }
        }
        snapshot.agentFiles = paths
    }
}
