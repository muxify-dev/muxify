import Foundation

/// Joins a Pane to the background session of Claude Code that it shows, and to what that session's hook reported.
///
/// A background session (a "job") runs under Claude Code's daemon, outside tmux, so its hook has no Pane to mark. It
/// writes a report by job instead. Claude Code's own files and `ps` say which job a Pane shows. Those files have no
/// documentation, so this is the only place that knows them (ADR 0148).
enum ClaudeJobs {
    /// What one Pane shows.
    enum Shown: Equatable {
        case job(String)
        /// Claude Code's list of sessions. `moved` is the job that the Pane's own conversation became.
        case agentList(moved: String)
        /// A job, but the files do not say which one.
        case unknown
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
        grep -Hos -e '"linkScanPath": *"[^"]*"' -e '"movedFromSessionId": *"[^"]*"' "$@" /dev/null | sed -n \\
            -e 's/^jobs\\/\\([0-9a-f]*\\)\\/state.json:"linkScanPath": *"\\(.*\\)"$/J\(s)transcript\(s)\\1\(s)\\2/p' \\
            -e 's/^jobs\\/\\([0-9a-f]*\\)\\/state.json:"movedFromSessionId": *"\\(.*\\)"$/J\(s)from\(s)\\1\(s)\\2/p'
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
            /// In a terminal: the job that its own conversation became.
            var parkedJobId: String?
            var name: String?
            /// True while no terminal shows the job.
            var unwatched: Bool?
            /// The folder that the file is in.
            var config = ""

            private enum CodingKeys: String, CodingKey { case pid, sessionId, kind, jobId, parkedJobId, name, unwatched }
        }

        var processes: [Process] = []
        /// The jobs that run, by job.
        var jobs: [String: Session] = [:]
        /// The programs in terminals whose own conversation became a job, by pid.
        var moved: [Int32: Session] = [:]
        /// The config folder of each program in a terminal that shows a job now, by pid.
        var showing: [Int32: String] = [:]
        var reports: [String: AgentReport] = [:]
        /// The last Transcript of a job, also after it stopped.
        var transcripts: [String: String] = [:]
        /// The conversation that a job was, by job. Claude Code keeps this until the job's first own message, and writes the
        /// job's Transcript only then.
        var origins: [String: String] = [:]
        /// Paths whose change can change the answer.
        var folders: [String] = []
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
                    guard var session: Session = decode(rest) else { continue }
                    session.config = config
                    if session.kind == "bg", let job = session.jobId { jobs[job] = session }
                    if session.parkedJobId != nil { moved[session.pid] = session }
                case "attached":
                    struct Attached: Decodable { let pid: Int32 }
                    if let attached: Attached = decode(rest) { showing[attached.pid] = config }
                case "transcript" where parts.count == 3: transcripts[parts[1]] = parts[2]
                case "from" where parts.count == 3: origins[parts[1]] = parts[2]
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

        /// The conversation that `job` was, while the job has no message, and so no Transcript, of its own. A session id starts
        /// with the job's, but not after `/clear`.
        func origin(of job: String) -> (id: String, transcript: String)? {
            guard let origin = origins[job], UUID(uuidString: origin) != nil, jobs[job]?.sessionId.hasPrefix(job) != false else { return nil }
            let folder = reports[job]?.transcript.map { ($0 as NSString).deletingLastPathComponent } ?? ""
            return (origin, folder.isEmpty ? "" : folder + "/\(origin).jsonl")
        }

        /// The report of `job`, unless it is still about an earlier conversation.
        func report(of job: String, conversation: String) -> AgentReport? {
            reports[job].flatMap { $0.conversation == conversation ? $0 : nil }
        }
    }

    // MARK: - The join

    /// What each Pane shows, by its index. A Pane that is not in the answer shows its own conversation.
    ///
    /// Claude Code names the job of `claude attach` in the command line. For the others it says only that a terminal shows a
    /// job, and which jobs a terminal shows. One such job is the answer for every Pane. With several, the Pane's title names
    /// the job, and one Pane and one job that are left belong together.
    static func shown(in panes: [TmuxPane], files: Files) -> [Int: Shown] {
        var answer: [Int: Shown] = [:]
        var open: [Int: [Files.Session]] = [:]
        for (index, pane) in panes.enumerated() where isCandidate(pane) {
            let tty = PaneCommandLines.name(of: pane.tty)
            guard let process = files.processes.first(where: { $0.tty == tty }) else { continue }
            if let job = process.attach {
                answer[index] = .job(job)
            } else if let config = files.showing[process.pid] {
                open[index] = files.jobs.values.filter { $0.config == config && $0.unwatched != true }
            } else if let own = files.moved[process.pid], let job = own.parkedJobId {
                if pane.title.contains(listTitle) {
                    answer[index] = .agentList(moved: job)
                } else {
                    // The title changes some 30 ms before the file that says that the terminal shows a job.
                    let named = files.jobs.values.filter { $0.config == own.config && names($0, title: pane.title) }
                    answer[index] = named.count == 1 ? .job(named[0].jobId ?? "") : .unknown
                }
            }
        }
        for (index, jobs) in open {
            let named = jobs.count == 1 ? jobs : jobs.filter { names($0, title: panes[index].title) }
            if named.count == 1, let job = named[0].jobId { answer[index] = .job(job) }
        }
        let left = open.keys.filter { answer[$0] == nil }
        let taken = answer.values.compactMap { if case .job(let job) = $0 { job } else { nil } }
        for index in left {
            let free = (open[index] ?? []).compactMap(\.jobId).filter { !taken.contains($0) }
            answer[index] = left.count == 1 && free.count == 1 ? .job(free[0]) : .unknown
        }
        return answer
    }

    /// The title of the list, after `2 awaiting input · ` when jobs wait.
    private static let listTitle = "claude agents"

    /// Whether `title` is the job's name. Claude Code cuts a long name and ends it with `…`.
    private static func names(_ job: Files.Session, title: String) -> Bool {
        guard let name = job.name, !name.isEmpty, let shown = Tmux.label(fromPaneTitle: title) else { return false }
        return shown == name || (shown.hasSuffix("…") && name.hasPrefix(shown.dropLast()))
    }

    /// Gives each Pane the conversation, Transcript and Status of the job that it shows, as if the job's hook had marked
    /// it. A Pane keeps its own Launcher: the daemon starts every job with the environment of its own first start.
    static func apply(_ files: Files, to snapshot: inout TmuxSnapshot) {
        let shown = shown(in: snapshot.panes, files: files)
        var jobs = Set<String>()
        for (index, shown) in shown {
            switch shown {
            case .unknown: lose(&snapshot.panes[index])
            case .job(let job):
                jobs.insert(job)
                join(&snapshot.panes[index], to: job, files: files)
            case .agentList(let job):
                jobs.insert(job)
                join(&snapshot.panes[index], to: job, files: files)
                if snapshot.panes[index].agentSendOff == nil { snapshot.panes[index].agentSendOff = .agentList }
            }
            let pane = snapshot.panes[index]
            for window in snapshot.windows.indices where snapshot.windows[window].activePaneID == pane.id {
                snapshot.windows[window].agent = pane.agent
            }
        }
        // A new job gets its name a second or two after a Pane shows it, so every job that a terminal shows can matter.
        let sessions = shown.isEmpty ? [] : files.jobs.values.filter { $0.unwatched != true || jobs.contains($0.jobId ?? "") }
        snapshot.agentFiles = files.folders + sessions.map { $0.config + "/sessions/\($0.pid).json" }.sorted()
            + jobs.sorted().map { files.reportsFolder + "/\($0).json" }
            + jobs.filter { files.origins[$0] != nil }.sorted().compactMap { job in
                files.jobs[job].map { $0.config + "/jobs/\(job)/state.json" }
            }
    }

    private static func join(_ pane: inout TmuxPane, to job: String, files: Files) {
        let origin = files.origin(of: job)
        guard let conversation = origin ?? files.conversation(of: job) else { return lose(&pane) }
        let report = origin == nil ? files.report(of: job, conversation: conversation.id) : files.reports[job]
        // A conversation that only moved has the Status that it had.
        let status = origin?.id == pane.agentConversation ? pane.agentStatus : ""
        pane.agent = AgentKind.claude.rawValue
        pane.agentStatus = report?.status == nil ? status : report?.statusMark ?? ""
        if report?.status != nil { pane.agentEvent = report?.event ?? "" } else if status.isEmpty { pane.agentEvent = "" }
        pane.agentConversation = conversation.id
        pane.agentTranscript = conversation.transcript
        if pane.agentLauncher.isEmpty { pane.agentLauncher = report?.launcher ?? "" }
        // The mark is about the start of the Pane's own conversation.
        pane.agentStarted = nil
    }

    private static func lose(_ pane: inout TmuxPane) {
        pane.agentStatus = ""
        pane.agentEvent = ""
        pane.agentSendOff = .unknownConversation
    }
}
