import Foundation
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// A Claude Code Transcript that a test writes a piece at a time, as the Agent does.
private struct ClaudeFile {
    let url: URL

    static func line(_ role: String, _ text: String) -> String {
        let content = try! String(decoding: JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
        return #"{"type":"\#(role)","timestamp":"2026-11-28T10:00:00.250Z","message":{"role":"\#(role)","content":\#(content)}}"# + "\n"
    }

    static func agentCall(_ id: String) -> String {
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Agent","input":{"prompt":"look"}}]}}"# + "\n"
    }

    static func toolUse(_ id: String, _ name: String, input: String) -> String {
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"# + "\n"
    }

    static func toolResult(_ id: String, _ text: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"\#(text)"}]}}"# + "\n"
    }

    /// What Claude Code writes when a background task ends.
    static func notice(taskID: String, status: String = "completed") -> String {
        let text = "<task-notification>\n<task-id>\(taskID)</task-id>\n<status>\(status)</status>\n<summary>Agent done</summary>\n<result>ok</result>\n</task-notification>"
        return #"{"type":"user","origin":{"kind":"task-notification"},"message":{"role":"user","content":"\#(text.replacingOccurrences(of: "\n", with: "\\n"))"}}"# + "\n"
    }

    static let compact = #"{"type":"system","subtype":"compact_boundary"}"# + "\n"

    /// `record` with the time `at`, as every record that Claude Code writes has one. It replaces the record's own time:
    /// JSONSerialization keeps the last of two equal keys on a Mac and the first on Linux.
    static func stamped(_ record: String, _ at: Date) -> String {
        let time = at.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let own = record.replacingOccurrences(of: #""timestamp":"[^"]*","#, with: "", options: .regularExpression)
        return #"{"timestamp":"\#(time)","# + own.dropFirst()
    }

    /// A sub-agent's background shell: its call, and the result that names its task.
    static func backgroundShell(_ id: String, task: String) -> String {
        toolUse(id, "Bash", input: #"{"command":"make test","run_in_background":true}"#)
            + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"Command running in background with ID: \#(task)"}]},"toolUseResult":{"stdout":"","stderr":"","interrupted":false,"backgroundTaskId":"\#(task)"}}"# + "\n"
    }

    /// A sub-agent's Monitor: its call, and the result that names its task and its timeout.
    static func monitor(_ id: String, task: String, timeoutMs: Int, persistent: Bool = false) -> String {
        toolUse(id, "Monitor", input: #"{"command":"tail -f log","description":"watch the log"}"#)
            + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"Monitor started (task \#(task))"}]},"toolUseResult":{"taskId":"\#(task)","timeoutMs":\#(timeoutMs),"persistent":\#(persistent)}}"# + "\n"
    }

    /// The Agent's `TaskStop` of `task`: its call, and the result that names the task.
    static func taskStop(_ id: String, task: String) -> String {
        toolUse(id, "TaskStop", input: #"{"task_id":"\#(task)"}"#)
            + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"Successfully stopped task: \#(task)"}]},"toolUseResult":{"message":"Successfully stopped task: \#(task)","task_id":"\#(task)","task_type":"local_agent"}}"# + "\n"
    }

    /// A task notification that Claude Code queues while the Agent works: `body` is `<status>…</status>` for a task that
    /// ended, `<event>…</event>` for a Monitor's event.
    static func queuedNotification(task: String, _ body: String) -> String {
        let text = "<task-notification>\n<task-id>\(task)</task-id>\n\(body)\n<summary>Background command done</summary>\n</task-notification>"
        let prompt = try! String(decoding: JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
        return #"{"type":"attachment","attachment":{"type":"queued_command","prompt":\#(prompt),"commandMode":"task-notification","origin":{"kind":"task-notification"}}}"# + "\n"
    }

    /// The `.meta.json` that Claude Code writes beside a sub-agent's own Transcript.
    static func meta(call: String, description: String, parent: String? = nil, type: String = "general-purpose") -> Data {
        let nested = parent.map { #","parentAgentId":"\#($0)","spawnDepth":2"# } ?? #","spawnDepth":1"#
        return Data(#"{"agentType":"\#(type)","description":"\#(description)","toolUseId":"\#(call)"\#(nested)}"#.utf8)
    }

    /// `count` Entries: a prompt and an answer, again and again.
    static func exchange(_ count: Int, from first: Int = 0) -> String {
        (first..<first + count).map { line($0 % 2 == 0 ? "user" : "assistant", "entry \($0)") }.joined()
    }

    func append(_ text: String) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.lock(); value += 1; lock.unlock() }
    var current: Int { lock.lock(); defer { lock.unlock() }; return value }
}

private func temporaryFolder(_ test: XCTestCase) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mxt-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
}

final class ConversationTailTests: XCTestCase {
    private func entries(of tail: ConversationTail) -> [Entry] { tail.sync { $0.entries } }

    func testAppendsInPiecesGiveTheSameEntriesAsAFullReadOfTheFinalFile() throws {
        let file = ClaudeFile(url: try temporaryFolder(self).appendingPathComponent("t.jsonl"))
        let full = ClaudeFile.exchange(6) + ClaudeFile.compact + ClaudeFile.line("user", "naïve — café 🙂") + ClaudeFile.exchange(3, from: 7)
        let bytes = Data(full.utf8)
        let tail = ConversationTail(file: file.url, kind: .claude)
        tail.start()
        defer { tail.stop() }
        // Cuts inside a line, and inside a character.
        var offset = 0
        for size in [1, 40, 7, 300, 11, 1000, 5, 2000] where offset < bytes.count {
            let end = min(offset + size, bytes.count)
            let handle = try { () -> FileHandle in
                if !FileManager.default.fileExists(atPath: file.url.path) { _ = FileManager.default.createFile(atPath: file.url.path, contents: nil) }
                return try FileHandle(forWritingTo: file.url)
            }()
            handle.seekToEndOfFile()
            handle.write(bytes[offset..<end])
            try handle.close()
            offset = end
        }
        if offset < bytes.count { try file.append(String(decoding: bytes[offset...], as: UTF8.self)) }
        let whole = TranscriptReader.conversation(in: bytes, kind: .claude)
        eventually("the tail has \(whole.entries.count) Entries") { entries(of: tail).count == whole.entries.count }
        XCTAssertEqual(entries(of: tail), whole.entries)
        XCTAssertEqual(tail.sync { $0.markers }, whole.markers)
        XCTAssertEqual(whole.markers, [Marker(before: 6, kind: .compacted)])
    }

    /// Codex 0.170.0 keeps its rollout open for the whole session and appends to it. On a Mac, FSEvents tells of those
    /// appends only when the file closes, so the tail must hear the file itself.
    func testAppendsToAFileThatTheAgentKeepsOpenAreReadBeforeItCloses() throws {
        let file = ClaudeFile(url: try temporaryFolder(self).appendingPathComponent("t.jsonl"))
        try file.append(ClaudeFile.exchange(2))
        let writer = try FileHandle(forWritingTo: file.url)
        defer { try? writer.close() }
        writer.seekToEndOfFile()
        let tail = ConversationTail(file: file.url, kind: .claude)
        tail.start()
        defer { tail.stop() }
        eventually("2 Entries") { entries(of: tail).count == 2 }
        for more in 2..<5 {
            writer.write(Data(ClaudeFile.exchange(1, from: more).utf8))
            eventually("\(more + 1) Entries while the file is open") { entries(of: tail).count == more + 1 }
        }
    }

    func testAFileThatGetsShorterIsReadAgainFromTheStartAndTheObserverIsTold() throws {
        let file = ClaudeFile(url: try temporaryFolder(self).appendingPathComponent("t.jsonl"))
        try file.append(ClaudeFile.exchange(6))
        let tail = ConversationTail(file: file.url, kind: .claude)
        let restarted = Counter()
        _ = tail.observe { if $0.restarted { restarted.add() } }
        tail.start()
        defer { tail.stop() }
        eventually("6 Entries") { entries(of: tail).count == 6 }
        try Data(ClaudeFile.exchange(2, from: 100).utf8).write(to: file.url)
        eventually("the tail starts again") { entries(of: tail).map(\.text) == ["entry 100", "entry 101"] }
        XCTAssertEqual(entries(of: tail).map(\.index), [0, 1])
        XCTAssertEqual(restarted.current, 1)
    }

    func testASubagentThatAppearsAfterItsCallGivesTheCallEntryAThreadAndTheObserverIsToldTheIndex() throws {
        let folder = try temporaryFolder(self)
        let file = ClaudeFile(url: folder.appendingPathComponent("s1.jsonl"))
        try file.append(ClaudeFile.line("user", "go") + ClaudeFile.agentCall("toolu_A") + ClaudeFile.line("assistant", "waiting"))
        let tail = ConversationTail(file: file.url, kind: .claude)
        let rewritten = Rewrites()
        _ = tail.observe { rewritten.add($0.rewritten) }
        tail.start()
        defer { tail.stop() }
        eventually("3 Entries") { entries(of: tail).count == 3 }
        XCTAssertEqual(entries(of: tail)[1].threads, [])

        let subagents = folder.appendingPathComponent("s1/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data(#"{"toolUseId":"toolu_A","description":"look around"}"#.utf8).write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        eventually("the call has a thread") { !entries(of: tail)[1].threads.isEmpty }
        XCTAssertEqual(entries(of: tail)[1].threads, [ThreadRef(id: "a1", kind: .claude, title: "look around")])
        XCTAssertEqual(rewritten.all, [1])
        XCTAssertEqual(entries(of: tail).count, 3, "the thread changed no Entry count")
    }
}

private final class Rewrites: @unchecked Sendable {
    private let lock = NSLock()
    private var indexes: [Int] = []
    func add(_ more: [Int]) { lock.lock(); indexes += more; lock.unlock() }
    var all: [Int] { lock.lock(); defer { lock.unlock() }; return indexes }
}

/// What a subscriber was sent, in order.
private final class Received: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ConversationItem] = []
    func add(_ items: [ConversationItem]) { lock.lock(); stored += items; lock.unlock() }
    var items: [ConversationItem] { lock.lock(); defer { lock.unlock() }; return stored }
    var entries: [ConversationEntry] { items.compactMap { if case .entry(let entry) = $0 { entry } else { nil } } }
    /// Each `subagents` item, in order.
    var subagents: [[Subagent]] { items.compactMap { if case .subagents(let list) = $0 { list } else { nil } } }
    /// Each `tasks` item, in order.
    var tasks: [[BackgroundTask]] { items.compactMap { if case .tasks(let list) = $0 { list } else { nil } } }
    /// Each `thread_activity` item, in order.
    var activity: [ThreadActivity] { items.compactMap { if case .threadActivity(let activity) = $0 { activity } else { nil } } }
    /// Whether the latest list says that the sub-agent runs. Nil while no list has it.
    func running(_ thread: String) -> Bool? { subagents.last?.first { $0.thread == thread }?.running }
    var heads: [ConversationHead] { items.compactMap { if case .head(let head) = $0 { head } else { nil } } }
}

final class ConversationFeedTests: XCTestCase {
    private var home: URL!
    private var roots: TranscriptRoots!

    override func setUpWithError() throws {
        home = try temporaryFolder(self)
        roots = TranscriptRoots(environment: ["CLAUDE_CODE_TMPDIR": home.appendingPathComponent("tmp").path], home: home)
    }

    /// Claude Code's output file of the task `task` of the session `session`, in the folder that `roots` names.
    private func output(of task: String, session: String) -> ClaudeFile {
        ClaudeFile(url: home.appendingPathComponent("tmp/claude-\(getuid())/-work/\(session)/tasks/\(task).output"))
    }

    private func transcript(_ id: String) -> ClaudeFile { ClaudeFile(url: roots.claude.appendingPathComponent("-work/\(id).jsonl")) }

    private func snapshot(conversation: String?, file: ClaudeFile?, status: String = "working", agent: String = "claude") -> TmuxSnapshot {
        TmuxSnapshot(windows: [], clients: [], panes: [
            TmuxPane(id: "%1", windowID: "@1", command: "claude", agent: agent, agentStatus: status, unread: false,
                     agentConversation: conversation ?? "", agentTranscript: file?.url.path ?? ""),
        ], serverRunning: true)
    }

    /// A Pane whose Agent's program runs and whose Extension has not reported a conversation.
    private func startingSnapshot(kind: AgentKind = .claude, conversation: String? = nil) -> TmuxSnapshot {
        var pane = TmuxPane(id: "%1", windowID: "@1", command: "2.1.337", agent: "", agentStatus: "", unread: false)
        pane.agentStart = AgentStart(kind: kind, since: 1_800_000_000, conversation: conversation)
        return TmuxSnapshot(windows: [], clients: [], panes: [pane], serverRunning: true)
    }

    private func subscribe(_ feed: ConversationFeed, after: Int? = nil, have: String? = nil,
                           starts: Bool = true, subagents: Bool = false, tasks: Bool = false) -> (ConversationFeed.Subscription, Received) {
        let received = Received()
        return (feed.subscribe(.pane("%1"), after: after, have: have, starts: starts, subagents: subagents, tasks: tasks) { received.add($0) }, received)
    }

    /// A Pane whose Agent started the background sub-agent `a1` at `at`, whose own Transcript has one record then.
    private func launched(_ id: String, at: Date) throws -> (parent: ClaudeFile, child: ClaudeFile) {
        let parent = transcript(id)
        try parent.append(ClaudeFile.stamped(ClaudeFile.line("user", "go"), at)
                          + ClaudeFile.stamped(ClaudeFile.toolUse("toolu_A", "Agent", input: #"{"prompt":"look","subagent_type":"Explore"}"#), at)
                          + ClaudeFile.stamped(ClaudeFile.toolResult("toolu_A", "Async agent launched successfully. agentId: a1"), at))
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        let child = ClaudeFile(url: subagents.appendingPathComponent("agent-a1.jsonl"))
        try child.append(ClaudeFile.stamped(ClaudeFile.line("user", "look"), at.addingTimeInterval(1)))
        try ClaudeFile.meta(call: "toolu_A", description: "look around", type: "Explore").write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        return (parent, child)
    }

    private func feed(following parent: ClaudeFile, _ id: String) -> ConversationFeed {
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: id, file: parent))
        return feed
    }

    func testASubagentThatWritesAfterItsNoticeRunsAgainUntilItsNextNotice() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-w1", at: t0)
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let feed = feed(following: parent, "c-w1")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list says that a1 stopped at its Notice") { received.running("a1") == false }

        // Its own background task woke it: it writes after the Notice.
        try child.append(ClaudeFile.stamped(ClaudeFile.line("assistant", "the build ended, I go on"), t0.addingTimeInterval(20)))
        eventually("a1 runs again") { received.running("a1") == true }
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(30)))
        eventually("a1 stops at its second Notice") { received.running("a1") == false }
        XCTAssertEqual(received.subagents.last, [Subagent(thread: "a1", title: "look around", name: "Explore", running: false)])
    }

    func testASubagentThatWaitsOnItsOwnBackgroundShellRunsUntilTheShellsNotice() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-w2", at: t0)
        try child.append(ClaudeFile.backgroundShell("t1", task: "bsh1").split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(2)) }.joined())
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let feed = feed(following: parent, "c-w2")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { !received.subagents.isEmpty }
        XCTAssertEqual(received.running("a1"), true, "a sub-agent that waits on its own open shell stopped at its Notice")

        try child.append(ClaudeFile.stamped(ClaudeFile.queuedNotification(task: "bsh1", "<status>completed</status>"), t0.addingTimeInterval(15)))
        eventually("a1 stops when its shell's notification came") { received.running("a1") == false }
    }

    func testASubagentThatWaitsOnItsOwnShellStopsWhenClaudeCodesOutputFileSaysTheShellWasKilled() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-w5", at: t0)
        try child.append(ClaudeFile.backgroundShell("t1", task: "bsh1").split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(2)) }.joined())
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let file = output(of: "bsh1", session: "c-w5")
        try file.append("building\nstill building\n")
        let feed = feed(following: parent, "c-w5")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { !received.subagents.isEmpty }
        XCTAssertEqual(received.running("a1"), true, "a sub-agent that waits on its own open shell stopped at its Notice")

        // No Transcript record follows: only the output file says that the shell ended.
        try file.append("[killed]\n")
        eventually("a1 stops when the output file ends with [killed]") { received.running("a1") == false }
    }

    func testASubagentThatWaitsOnItsOwnShellStopsWhenClaudeCodesOutputFileSaysTheShellExited() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-w6", at: t0)
        try child.append(ClaudeFile.backgroundShell("t1", task: "bsh1").split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(2)) }.joined())
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let file = output(of: "bsh1", session: "c-w6")
        try file.append("done soon [exited with code 0]\n")
        let feed = feed(following: parent, "c-w6")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { !received.subagents.isEmpty }
        XCTAssertEqual(received.running("a1"), true, "a line that only contains the end text is not the end line")

        try file.append("\n[exited with code 0]\n\n")
        eventually("a1 stops when the output file ends with [exited with code 0]") { received.running("a1") == false }
    }

    func testASubagentThatWaitsOnAMonitorStopsWhenTheMonitorExpires() throws {
        // By its event.
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-w3", at: t0)
        try child.append(ClaudeFile.monitor("t1", task: "m1", timeoutMs: 1_800_000).split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(2)) }.joined())
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let feed = feed(following: parent, "c-w3")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { !received.subagents.isEmpty }
        XCTAssertEqual(received.running("a1"), true, "a sub-agent that waits on its own Monitor stopped at its Notice")
        try child.append(ClaudeFile.stamped(ClaudeFile.queuedNotification(task: "m1", "<event>[Monitor expired after 30m]</event>"), t0.addingTimeInterval(20)))
        eventually("a1 stops at the Monitor's expired event") { received.running("a1") == false }

        // By its deadline, with no record: the Host makes the list again then.
        let now = Date()
        let (late, lateChild) = try launched("c-w4", at: now)
        try lateChild.append(ClaudeFile.monitor("t1", task: "m2", timeoutMs: 2500).split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", now) }.joined())
        // After the sub-agent's last record (`launched` writes one a second after its start).
        try late.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), now.addingTimeInterval(1.2)))
        let lateFeed = self.feed(following: late, "c-w4")
        let (lateSubscription, lateReceived) = subscribe(lateFeed, subagents: true)
        defer { lateSubscription.cancel() }
        eventually("the list") { !lateReceived.subagents.isEmpty }
        XCTAssertEqual(lateReceived.running("a1"), true, "a sub-agent that waits on its own Monitor stopped at its Notice")
        eventually("a1 stops when its Monitor's timeout passed") { lateReceived.running("a1") == false }
    }

    func testASubagentThatItsParentStopsEndsThoughItsOwnShellIsOpenAndRunsAgainWhenItWritesLater() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-s1", at: t0)
        try child.append(ClaudeFile.backgroundShell("t1", task: "bsh1").split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(2)) }.joined())
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let feed = feed(following: parent, "c-s1")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { !received.subagents.isEmpty }
        XCTAssertEqual(received.running("a1"), true, "a sub-agent that waits on its own open shell stopped at its Notice")

        // The stop kills the shell, and no Transcript says so.
        try parent.append(ClaudeFile.taskStop("ts1", task: "a1").split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", t0.addingTimeInterval(12)) }.joined())
        eventually("a1 ends at its parent's TaskStop") { received.running("a1") == false }

        try child.append(ClaudeFile.stamped(ClaudeFile.line("assistant", "a new message woke me"), t0.addingTimeInterval(20)))
        eventually("a1 runs again when it writes after the stop") { received.running("a1") == true }
    }

    func testASubagentWhoseParentWasKilledEndsWithNoNoticeOfItsOwn() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-s2", at: t0)
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        try child.append(ClaudeFile.stamped(ClaudeFile.toolUse("toolu_B", "Agent", input: #"{"prompt":"dig","run_in_background":true}"#), t0.addingTimeInterval(2))
                         + ClaudeFile.stamped(ClaudeFile.toolResult("toolu_B", "Async agent launched successfully. agentId: b2"), t0.addingTimeInterval(2)))
        try ClaudeFile(url: subagents.appendingPathComponent("agent-b2.jsonl")).append(ClaudeFile.stamped(ClaudeFile.line("user", "dig"), t0.addingTimeInterval(3)))
        try ClaudeFile.meta(call: "toolu_B", description: "dig deeper", parent: "a1").write(to: subagents.appendingPathComponent("agent-b2.meta.json"))
        let feed = feed(following: parent, "c-s2")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("both sub-agents run") { received.running("a1") == true && received.running("b2") == true }

        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1", status: "killed"), t0.addingTimeInterval(10)))
        eventually("a1 ends at its Notice") { received.running("a1") == false }
        XCTAssertEqual(received.running("b2"), false, "a sub-agent of a killed sub-agent still runs")
    }

    func testANestedSubagentIsAThreadOfItsParentsChatAndInTheListUnderItsParent() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-n1", at: t0)
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        try child.append(ClaudeFile.stamped(ClaudeFile.toolUse("toolu_B", "Agent", input: #"{"prompt":"dig","subagent_type":"Explore"}"#), t0.addingTimeInterval(2)))
        try ClaudeFile(url: subagents.appendingPathComponent("agent-b2.jsonl")).append(ClaudeFile.stamped(ClaudeFile.line("user", "dig"), t0.addingTimeInterval(3)))
        try ClaudeFile.meta(call: "toolu_B", description: "dig deeper", parent: "a1", type: "Explore").write(to: subagents.appendingPathComponent("agent-b2.meta.json"))
        let feed = feed(following: parent, "c-n1")
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("both sub-agents in the list") { received.subagents.last?.count == 2 }
        XCTAssertEqual(received.subagents.last, [Subagent(thread: "a1", title: "look around", name: "Explore", running: true,
                                                          now: .init(tool: "Agent", summary: "dig")),
                                                 Subagent(thread: "b2", parent: "a1", title: "dig deeper", name: "Explore", running: true)])

        let thread = Received()
        let threadSubscription = feed.subscribe(.thread(id: "a1", kind: .claude, parent: "c-n1"), after: nil, have: nil, subagents: true) { thread.add($0) }
        defer { threadSubscription.cancel() }
        eventually("the call in a1's chat has its thread") { thread.entries.contains { !$0.entry.threads.isEmpty } }
        XCTAssertEqual(thread.entries.last { !$0.entry.threads.isEmpty }?.entry.threads, [ThreadRef(id: "b2", kind: .claude, title: "dig deeper")])
        XCTAssertEqual(thread.subagents, [], "a sub-agent's chat got a list: the Pane's has every depth")
    }

    func testAClientThatDidNotAskForTheListGetsNone() throws {
        let (parent, _) = try launched("c-n2", at: Date(timeIntervalSince1970: 1_800_000_000))
        let feed = feed(following: parent, "c-n2")
        let (asked, askedReceived) = subscribe(feed, subagents: true)
        defer { asked.cancel() }
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the list to the client that asked") { askedReceived.running("a1") == true }
        eventually("the Entries") { received.entries.count == 3 }
        XCTAssertEqual(received.subagents, [])
    }

    /// `lines`, each stamped with `at`.
    private func stamped(_ lines: String, _ at: Date) -> String {
        lines.split(separator: "\n").map { ClaudeFile.stamped(String($0) + "\n", at) }.joined()
    }

    func testThePanesOwnBackgroundShellIsATaskWithNoOwnerUntilItsNotification() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = transcript("c-t1")
        try parent.append(ClaudeFile.stamped(ClaudeFile.line("user", "go"), t0) + stamped(ClaudeFile.backgroundShell("t1", task: "bsh1"), t0.addingTimeInterval(1)))
        let feed = feed(following: parent, "c-t1")
        let (subscription, received) = subscribe(feed, tasks: true)
        defer { subscription.cancel() }
        eventually("the shell in the list") { received.tasks.last == [BackgroundTask(id: "bsh1", kind: .shell, title: "make test")] }

        try parent.append(ClaudeFile.stamped(ClaudeFile.queuedNotification(task: "bsh1", "<status>completed</status>"), t0.addingTimeInterval(20)))
        eventually("the list is empty at the notification") { received.tasks.last == [] }
    }

    func testABackgroundShellIsCalledByItsDescriptionElseByItsCommand() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = transcript("c-t2")
        // Newer Claude Code writes `run_in_background` as the string "true".
        let described = ClaudeFile.toolUse("t1", "Bash", input: #"{"command":"make test","description":"Run the suite","run_in_background":"true"}"#)
            + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"running"}]},"toolUseResult":{"backgroundTaskId":"bsh1"}}"# + "\n"
        try parent.append(ClaudeFile.stamped(ClaudeFile.line("user", "go"), t0) + stamped(described, t0.addingTimeInterval(1))
                          + stamped(ClaudeFile.backgroundShell("t2", task: "bsh2"), t0.addingTimeInterval(2)))
        let feed = feed(following: parent, "c-t2")
        let (subscription, received) = subscribe(feed, tasks: true)
        defer { subscription.cancel() }
        eventually("both shells, in the order they started") {
            received.tasks.last == [BackgroundTask(id: "bsh1", kind: .shell, title: "Run the suite"),
                                    BackgroundTask(id: "bsh2", kind: .shell, title: "make test")]
        }
    }

    func testASubagentsMonitorIsATaskWithItsOwnerAndTheListOfSubagentsStaysAsItWas() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-t3", at: t0)
        try child.append(stamped(ClaudeFile.monitor("t1", task: "m1", timeoutMs: 1_800_000), t0.addingTimeInterval(2)))
        let feed = feed(following: parent, "c-t3")
        let (subscription, received) = subscribe(feed, subagents: true, tasks: true)
        defer { subscription.cancel() }
        eventually("the Monitor in the list") { received.tasks.last == [BackgroundTask(id: "m1", owner: "a1", kind: .monitor, title: "watch the log")] }
        XCTAssertEqual(received.running("a1"), true)

        try child.append(ClaudeFile.stamped(ClaudeFile.queuedNotification(task: "m1", "<event>[Monitor expired after 30m]</event>"), t0.addingTimeInterval(20)))
        eventually("the list is empty when the Monitor expired") { received.tasks.last == [] }
    }

    func testAStoppedSubagentsShellLeavesTheListAndStaysOutWhenItWakes() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-t4", at: t0)
        try child.append(stamped(ClaudeFile.backgroundShell("t1", task: "bsh1"), t0.addingTimeInterval(2)))
        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1"), t0.addingTimeInterval(10)))
        let feed = feed(following: parent, "c-t4")
        let (subscription, received) = subscribe(feed, subagents: true, tasks: true)
        defer { subscription.cancel() }
        eventually("the shell in the list") { received.tasks.last == [BackgroundTask(id: "bsh1", owner: "a1", kind: .shell, title: "make test")] }

        try parent.append(stamped(ClaudeFile.taskStop("ts1", task: "a1"), t0.addingTimeInterval(12)))
        eventually("the shell leaves with its sub-agent") { received.tasks.last == [] }

        // The sub-agent wakes and starts a shell of its own: only that one shows.
        try child.append(ClaudeFile.stamped(ClaudeFile.line("assistant", "a new message woke me"), t0.addingTimeInterval(20))
                         + stamped(ClaudeFile.backgroundShell("t2", task: "bsh2"), t0.addingTimeInterval(21)))
        eventually("the new shell") { received.tasks.last == [BackgroundTask(id: "bsh2", owner: "a1", kind: .shell, title: "make test")] }
    }

    /// What Claude Code appends when a session moves to the background, at `at`.
    private func moved(_ at: Date) -> String {
        ClaudeFile.stamped(#"{"type":"continued-in","sessionId":"old","continuedInSessionId":"new"}"# + "\n", at)
    }

    private func snapshot(_ id: String, _ file: ClaudeFile, started: Date?, sendOff: AgentSendOff? = nil) -> TmuxSnapshot {
        var snapshot = snapshot(conversation: id, file: file, status: "done")
        snapshot.panes[0].agentStarted = started
        snapshot.panes[0].agentSendOff = sendOff
        return snapshot
    }

    func testAConversationThatMovedAfterThePanesStartSaysSoWhenTheHostCannotFollowIt() throws {
        let file = transcript("c-m1")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot("c-m1", file, started: Date().addingTimeInterval(-60)))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the open") { received.entries.count == 2 }
        XCTAssertNil(received.heads.last?.adapterFailure)

        let at = Date()
        try file.append(moved(at))
        eventually("the head says that the conversation moved") { received.heads.last?.adapterFailure == ConversationFeed.lostConversation }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(at), ConversationFeed.moveGrace - 0.1, "the Host had no time to join the Pane")

        // The user starts the old conversation again in this Pane: the record is now of an earlier run.
        feed.update(snapshot("c-m1", file, started: Date().addingTimeInterval(1)))
        eventually("the chat is live again") { received.heads.last.map { $0.adapterFailure == nil } == true }
    }

    func testARecordOfAnEarlierRunAndAPaneWithNoStartMarkLeaveTheChatLive() throws {
        for (id, started) in [("c-m2", Date()), ("c-m3", nil)] {
            let file = transcript(id)
            try file.append(ClaudeFile.exchange(2) + moved(Date().addingTimeInterval(-3600)))
            let feed = ConversationFeed(roots: roots)
            feed.update(snapshot(id, file, started: started))
            let (subscription, received) = subscribe(feed)
            defer { subscription.cancel() }
            eventually("the open of \(id)") { received.entries.count == 2 }
            XCTAssertEqual(received.heads.map(\.adapterFailure), [nil], id)
        }
    }

    func testAPaneThatShowsAnUnknownConversationSaysSoUntilTheHostKnowsIt() throws {
        let file = transcript("c-m4")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot("c-m4", file, started: nil, sendOff: .unknownConversation))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the open") { received.heads.first?.adapterFailure == ConversationFeed.lostConversation }

        let next = transcript("c-m5")
        try next.append(ClaudeFile.exchange(4))
        feed.update(snapshot("c-m5", next, started: nil))
        eventually("the new conversation") { received.heads.last.map { $0.id == "c-m5" && $0.adapterFailure == nil && $0.count == 4 } == true }
    }

    func testWhileThePaneShowsTheAgentListSendIsOffAndTheChatStaysLive() throws {
        let file = transcript("c-m6")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot("c-m6", file, started: nil))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the open") { received.entries.count == 2 }
        XCTAssertNil(received.heads.last?.sendOff)

        feed.update(snapshot("c-m6", file, started: nil, sendOff: .agentList))
        eventually("Send goes off") { received.heads.last?.sendOff == ConversationFeed.agentListShows }
        XCTAssertNil(received.heads.last?.adapterFailure)
        try file.append(ClaudeFile.exchange(1, from: 2))
        eventually("the background session's new Entry") { received.entries.count == 3 }

        feed.update(snapshot("c-m6", file, started: nil))
        eventually("Send is on again") { received.heads.last.map { $0.sendOff == nil } == true }
    }

    func testTheHeadSaysThatTheAgentsOwnReviewerDecidesUntilItHas() throws {
        let file = transcript("c-m7")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        var reviewed = snapshot(conversation: "c-m7", file: file, status: "working")
        reviewed.panes[0].agentReviews = true
        feed.update(reviewed)
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the review") { received.heads.last?.autoReview == true }

        reviewed.panes[0].agentReviews = false
        feed.update(reviewed)
        eventually("the end of the review") { received.heads.last?.autoReview == false }
        XCTAssertEqual(received.heads.last?.status, .working)
    }

    func testTheTasksOfASubagentUnderAKilledSubagentLeaveTheListToo() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-t5", at: t0)
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        try child.append(ClaudeFile.stamped(ClaudeFile.toolUse("toolu_B", "Agent", input: #"{"prompt":"dig","run_in_background":true}"#), t0.addingTimeInterval(2)))
        let nested = ClaudeFile(url: subagents.appendingPathComponent("agent-b2.jsonl"))
        try nested.append(ClaudeFile.stamped(ClaudeFile.line("user", "dig"), t0.addingTimeInterval(3)) + stamped(ClaudeFile.monitor("t1", task: "m1", timeoutMs: 1_800_000), t0.addingTimeInterval(4)))
        try ClaudeFile.meta(call: "toolu_B", description: "dig deeper", parent: "a1").write(to: subagents.appendingPathComponent("agent-b2.meta.json"))
        let feed = feed(following: parent, "c-t5")
        let (subscription, received) = subscribe(feed, subagents: true, tasks: true)
        defer { subscription.cancel() }
        eventually("the nested Monitor in the list") { received.tasks.last == [BackgroundTask(id: "m1", owner: "b2", kind: .monitor, title: "watch the log")] }

        try parent.append(ClaudeFile.stamped(ClaudeFile.notice(taskID: "a1", status: "killed"), t0.addingTimeInterval(10)))
        eventually("the list is empty") { received.tasks.last == [] }
    }

    func testAClientThatDidNotDeclareTasksGetsNoTasksItem() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let parent = transcript("c-t6")
        try parent.append(ClaudeFile.stamped(ClaudeFile.line("user", "go"), t0) + stamped(ClaudeFile.backgroundShell("t1", task: "bsh1"), t0.addingTimeInterval(1)))
        let feed = feed(following: parent, "c-t6")
        let (asked, askedReceived) = subscribe(feed, subagents: true, tasks: true)
        defer { asked.cancel() }
        let (listed, listedReceived) = subscribe(feed, subagents: true)
        defer { listed.cancel() }
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the list to the client that asked") { askedReceived.tasks.last?.count == 1 }
        eventually("the Entries") { received.entries.count == 3 && listedReceived.entries.count == 3 }
        XCTAssertEqual(received.tasks, [])
        XCTAssertEqual(listedReceived.tasks, [], "a client that declared only `subagents` got the tasks")
    }

    func testOpeningGivesTheHeadAndTheLastEntriesAndThenWhatTheAgentWrites() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(5))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the head and 5 Entries") { received.items.count == 6 }
        XCTAssertEqual(received.heads, [ConversationHead(agent: .claude, id: "c-1", count: 5, status: .working)])
        XCTAssertEqual(received.entries.map(\.entry.index), [0, 1, 2, 3, 4])
        XCTAssertEqual(received.entries.map(\.entry.turn), [1, 1, 2, 2, 3], "a prompt opens a turn")

        try file.append(ClaudeFile.exchange(3, from: 5))
        eventually("3 more Entries") { received.entries.count == 8 }
        XCTAssertEqual(received.entries.map(\.entry.index), Array(0..<8))
        XCTAssertEqual(received.entries.last?.entry.text, "entry 7")
        XCTAssertEqual(received.heads.count, 1, "an append is no new head")
    }

    func testAnOpenOfALongConversationGivesOnlyTheLastTwoHundred() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(450))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("200 Entries") { received.entries.count == 200 }
        XCTAssertEqual(received.entries.map(\.entry.index), Array(250..<450))
        XCTAssertEqual(received.heads.first?.count, 450)

        // `after` far behind is the same as an open.
        let (far, farReceived) = subscribe(feed, after: 3, have: "c-1")
        defer { far.cancel() }
        eventually("200 Entries for after 3") { farReceived.entries.count == 200 }
        XCTAssertEqual(farReceived.entries.map(\.entry.index), Array(250..<450))
    }

    func testAfterGivesTheEntriesAfterItOnlyForTheConversationTheClientHolds() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(10))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (resumed, got) = subscribe(feed, after: 6, have: "c-1")
        let (other, otherGot) = subscribe(feed, after: 6, have: "c-0")
        let (unknown, unknownGot) = subscribe(feed, after: 6, have: nil)
        defer { [resumed, other, unknown].forEach { $0.cancel() } }
        eventually("the Entries") { got.entries.count == 3 && otherGot.entries.count == 10 && unknownGot.entries.count == 10 }
        XCTAssertEqual(got.entries.map(\.entry.index), [7, 8, 9])
        XCTAssertEqual(got.heads.first?.count, 10)
        XCTAssertEqual(otherGot.entries.map(\.entry.index), Array(0..<10), "a different id ignores after")
    }

    func testANewConversationIdGivesANewHeadAndTheNewFilesEntriesFromZero() throws {
        let first = transcript("c-1"), second = transcript("c-2")
        try first.append(ClaudeFile.exchange(4))
        try second.append(ClaudeFile.line("user", "after clear"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: first))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("4 Entries") { received.entries.count == 4 }

        feed.update(snapshot(conversation: "c-2", file: second))
        eventually("the new head and its Entry") { received.heads.count == 2 && received.entries.count == 5 }
        XCTAssertEqual(received.heads.last, ConversationHead(agent: .claude, id: "c-2", count: 1, status: .working))
        let newHead = try XCTUnwrap(received.items.firstIndex { if case .head(let head) = $0 { head.id == "c-2" } else { false } })
        XCTAssertEqual(received.items.count - newHead, 2, "the new head comes right before the new file's Entry")
        XCTAssertEqual(received.entries.last?.entry.index, 0)
        XCTAssertEqual(received.entries.last?.entry.text, "after clear")

        try first.append(ClaudeFile.line("user", "old file moves on"))
        try second.append(ClaudeFile.line("assistant", "new file"))
        eventually("the new file's append") { received.entries.last?.entry.text == "new file" }
        XCTAssertFalse(received.entries.contains { $0.entry.text == "old file moves on" }, "the old file is no longer followed")
    }

    func testAStatusChangeAndAPaneWithoutAnAgentGiveHeads() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("2 Entries") { received.entries.count == 2 }
        feed.update(snapshot(conversation: "c-1", file: file, status: "done"))
        eventually("a head with done") { received.heads.last?.status == .done }
        XCTAssertEqual(received.heads.last, ConversationHead(agent: .claude, id: "c-1", count: 2, status: .done))
        feed.update(snapshot(conversation: "c-1", file: file, agent: ""))
        eventually("a head with no Agent") { received.heads.last?.agent == nil }
        XCTAssertEqual(received.heads.last, ConversationHead(agent: nil, id: nil, count: 0, status: nil))
        XCTAssertEqual(received.entries.count, 2)
    }

    func testAConversationWithNoFileYetOpensEmptyAndGivesItsEntriesWhenTheFileComes() throws {
        let file = transcript("c-1")
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("an empty head") { received.heads.count == 1 }
        XCTAssertEqual(received.heads.first?.count, 0)
        try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.append(ClaudeFile.exchange(2))
        // A Pane update looks for the file again, as a status report of the Agent gives one.
        eventually("the 2 Entries") {
            feed.update(snapshot(conversation: "c-1", file: file))
            return received.entries.count == 2
        }
        XCTAssertEqual(received.entries.map(\.entry.index), [0, 1])
    }

    func testAMarkerComesBeforeTheEntryItNames() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(2) + ClaudeFile.compact + ClaudeFile.line("user", "after"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the items") { received.items.count == 5 }
        XCTAssertEqual(received.items[3], .marker(Marker(before: 2, kind: .compacted)))
        if case .entry(let entry) = received.items[4] { XCTAssertEqual(entry.entry.index, 2) } else { XCTFail("\(received.items)") }
        try file.append(ClaudeFile.compact)
        eventually("the trailing Marker") { received.items.count == 6 }
        XCTAssertEqual(received.items[5], .marker(Marker(before: 3, kind: .compacted)))
    }

    func testATextOverFourKibIsCutOnACharacterBoundaryWithItsFullSizeAndTheWholeEntryIsAvailable() async throws {
        let file = transcript("c-1")
        let long = String(repeating: "a", count: 4095) + "é" + String(repeating: "b", count: 100)
        try file.append(ClaudeFile.line("user", "short") + ClaudeFile.line("assistant", long))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        await eventually("2 Entries") { received.entries.count == 2 }
        XCTAssertNil(received.entries[0].clipped)
        let clipped = received.entries[1]
        XCTAssertEqual(clipped.entry.text, String(repeating: "a", count: 4095), "the two bytes of é do not fit, so the cut is before it")
        XCTAssertEqual(clipped.clipped, long.utf8.count)

        let whole = try await feed.entry(of: "c-1", at: 1)
        XCTAssertEqual(whole.entry.text, long)
        XCTAssertNil(whole.clipped)
        let ranged = try await feed.entries(of: "c-1", from: 1, to: 50)
        XCTAssertEqual(ranged.map(\.clipped), [long.utf8.count], "a range is cut as the push is")
        let past = try await feed.entries(of: "c-1", from: 5, to: 6)
        XCTAssertEqual(past, [], "a range past the end is empty")
        do { _ = try await feed.entries(of: "c-1", from: 0, to: 200); XCTFail("too many") } catch { XCTAssertEqual((error as? ConversationFeedError).map { "\($0)" }?.hasPrefix("invalidRange"), true) }
        do { _ = try await feed.entries(of: "c-1", from: 3, to: 1); XCTFail("backwards") } catch {}
        do { _ = try await feed.entry(of: "c-1", at: 2); XCTFail("no Entry") } catch { XCTAssertEqual(error as? ConversationFeedError, .noEntry(2)) }
        do { _ = try await feed.entry(of: "nope", at: 0); XCTFail("unknown") } catch { XCTAssertEqual(error as? ConversationFeedError, .unknownConversation("nope")) }
    }

    func testAWholeEntryIsCutAtEightMebibytesAndKeepsClipped() async throws {
        let file = transcript("c-1")
        let huge = String(repeating: "x", count: ConversationFeed.wholeBytes + 10)
        try file.append(ClaudeFile.line("assistant", huge))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: file))
        let whole = try await feed.entry(of: "c-1", at: 0)
        XCTAssertEqual(whole.entry.text.utf8.count, ConversationFeed.wholeBytes)
        XCTAssertEqual(whole.clipped, ConversationFeed.wholeBytes + 10)
    }

    func testTwoSubscribersOfOneFileShareOneTailAndTheLastOneStopsIt() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(3))
        let opens = Counter()
        let feed = ConversationFeed(roots: roots, fileOpened: { opens.add() })
        feed.update(snapshot(conversation: "c-1", file: file))
        let (one, first) = subscribe(feed)
        let (two, second) = subscribe(feed)
        eventually("both have 3 Entries") { first.entries.count == 3 && second.entries.count == 3 }
        XCTAssertEqual(opens.current, 1, "one tail read the file once for both")
        XCTAssertEqual(feed.tailCount, 1)

        try file.append(ClaudeFile.line("user", "more"))
        eventually("both have 4") { first.entries.count == 4 && second.entries.count == 4 }
        XCTAssertEqual(opens.current, 2, "one more read for the append, not one for each subscriber")

        one.cancel()
        eventually("one subscriber left") { feed.tailCount == 1 && feed.subscriberCount == 1 }
        two.cancel()
        eventually("only the warm tail is left") { feed.tailCount == 1 && !feed.hasSubscribers }
        feed.stop()
        eventually("no tail left") { feed.tailCount == 0 }
    }

    func testAStartingPaneGivesAStartingHeadAndThenTheConversationTheExtensionReports() throws {
        let feed = ConversationFeed(roots: roots)
        feed.update(startingSnapshot())
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("a starting head") { received.heads.count == 1 }
        XCTAssertEqual(received.heads, [ConversationHead(agent: .claude, id: nil, count: 0, status: nil, starting: true)])

        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(2))
        feed.update(snapshot(conversation: "c-1", file: file))
        eventually("the head of the conversation and its Entries") { received.heads.count == 2 && received.entries.count == 2 }
        XCTAssertEqual(received.heads.last?.id, "c-1")
        XCTAssertEqual(received.heads.last?.starting, false)
        XCTAssertEqual(received.entries.map(\.entry.index), [0, 1])
    }

    func testAStartThatResumesAConversationGivesItsEntriesAtOnce() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(3))
        let feed = ConversationFeed(roots: roots)
        feed.update(startingSnapshot(conversation: "c-1"))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the head and 3 Entries") { received.heads.count == 1 && received.entries.count == 3 }
        XCTAssertEqual(received.heads.first, ConversationHead(agent: .claude, id: "c-1", count: 3, status: nil, starting: true))
    }

    func testAPaneThatStartsAndThenStopsGivesAHeadWithNoAgent() throws {
        let feed = ConversationFeed(roots: roots)
        feed.update(startingSnapshot(kind: .codex))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("a starting head") { received.heads.last?.agent == .codex }
        feed.update(snapshot(conversation: nil, file: nil, agent: ""))
        eventually("a head with no Agent") { received.heads.last?.agent == nil }
        XCTAssertEqual(received.heads.last, ConversationHead(agent: nil, id: nil, count: 0, status: nil))
    }

    /// A phone from before the `agent-phase` capability shows the Chat View for any head with an Agent, and its Send
    /// would type into the Agent's start-up screen.
    func testAClientThatDoesNotKnowStartsSeesNoAgentUntilTheExtensionReports() throws {
        let feed = ConversationFeed(roots: roots)
        feed.update(startingSnapshot())
        let (subscription, received) = subscribe(feed, starts: false)
        defer { subscription.cancel() }
        eventually("a head") { received.heads.count == 1 }
        XCTAssertEqual(received.heads, [ConversationHead(agent: nil, id: nil, count: 0, status: nil)])

        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(2))
        feed.update(snapshot(conversation: "c-1", file: file))
        eventually("the head of the conversation") { received.heads.last?.id == "c-1" }
        XCTAssertEqual(received.heads.last?.agent, .claude)
    }

    func testASubscriberThatComesLaterGetsTheEntriesOfARunningAgentWithNoNewRead() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(5))
        let opens = Counter()
        let feed = ConversationFeed(roots: roots, fileOpened: { opens.add() })
        feed.update(snapshot(conversation: "c-1", file: file))
        eventually("the warm tail has read the file") { opens.current == 1 && feed.tailCount == 1 }

        let (subscription, received) = subscribe(feed)
        eventually("the head and 5 Entries") { received.items.count == 6 }
        XCTAssertEqual(received.heads, [ConversationHead(agent: .claude, id: "c-1", count: 5, status: .working)])
        XCTAssertEqual(opens.current, 1, "the subscriber reads nothing: the tail was warm")
        XCTAssertEqual(feed.tailCount, 1)
        subscription.cancel()
        XCTAssertEqual(feed.tailCount, 1, "the warm tail stays for the next subscriber")

        feed.update(snapshot(conversation: "c-1", file: file, agent: ""))
        eventually("the tail of an Agent that stopped is let go") { feed.tailCount == 0 }
    }

    func testAWarmTailFindsTheFileOfAPaneThatRecordedNone() throws {
        let file = transcript("c-1")
        try file.append(ClaudeFile.exchange(2))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: nil))
        eventually("a tail for the file that the walk found") { feed.tailCount == 1 }
        feed.update(snapshot(conversation: "c-2", file: nil))
        eventually("a conversation with no file has no tail") { feed.tailCount == 0 }
        feed.stop()
    }

    func testASubagentIsFollowedByItsThreadAndAParentsCallGetsItsThreadLater() throws {
        let parent = transcript("c-1")
        try parent.append(ClaudeFile.line("user", "go") + ClaudeFile.agentCall("toolu_A"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-1", file: parent))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("2 Entries") { received.entries.count == 2 }

        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        let child = ClaudeFile(url: subagents.appendingPathComponent("agent-a1.jsonl"))
        try child.append(ClaudeFile.line("user", "look") + ClaudeFile.line("assistant", "found it"))
        try Data(#"{"toolUseId":"toolu_A","description":"look around"}"#.utf8).write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        eventually("the call Entry is sent again with its thread") { received.entries.count == 3 }
        XCTAssertEqual(received.entries[2].entry.index, 1)
        XCTAssertEqual(received.entries[2].entry.threads, [ThreadRef(id: "a1", kind: .claude, title: "look around")])

        let threadReceived = Received()
        let thread = feed.subscribe(.thread(id: "a1", kind: .claude, parent: "c-1"), after: nil, have: nil) { threadReceived.add($0) }
        defer { thread.cancel() }
        eventually("the thread's Entries") { threadReceived.entries.count == 2 }
        XCTAssertEqual(threadReceived.heads, [ConversationHead(agent: .claude, id: "a1", count: 2, status: nil)])
        XCTAssertEqual(threadReceived.entries.map(\.entry.text), ["look", "found it"])
        try child.append(ClaudeFile.line("assistant", "and more"))
        eventually("the thread's append") { threadReceived.entries.count == 3 }
    }

    func testABackgroundSubagentIsInTheListWithWhatItDoesUntilItsNoticeCame() throws {
        let parent = transcript("c-3")
        try parent.append(ClaudeFile.line("user", "go") + ClaudeFile.toolUse("toolu_A", "Agent", input: #"{"prompt":"look"}"#)
                          + ClaudeFile.toolResult("toolu_A", "Async agent launched successfully. agentId: a1"))
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        let child = ClaudeFile(url: subagents.appendingPathComponent("agent-a1.jsonl"))
        try child.append(ClaudeFile.line("user", "look") + ClaudeFile.toolUse("t1", "Bash", input: #"{"command":"make test"}"#))
        try Data(#"{"toolUseId":"toolu_A","description":"look around"}"#.utf8).write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-3", file: parent))
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        func a1(tools: Int, now: Subagent.Now? = nil, running: Bool = true) -> [Subagent] {
            [Subagent(thread: "a1", title: "look around", name: "Claude Code", running: running, tools: tools, now: now)]
        }
        eventually("the running tool") { received.subagents.last == a1(tools: 0, now: .init(tool: "Bash", summary: "make test")) }

        try child.append(ClaudeFile.toolResult("t1", "done") + ClaudeFile.toolUse("t2", "Read", input: #"{"file_path":"/tmp/a"}"#))
        eventually("a tool done and the next one running") { received.subagents.last == a1(tools: 1, now: .init(tool: "Read", summary: "/tmp/a")) }
        try child.append(ClaudeFile.toolResult("t2", "done"))
        eventually("idle") { received.subagents.last == a1(tools: 2) }

        try parent.append(ClaudeFile.notice(taskID: "a1"))
        eventually("done at its notice") { received.subagents.last == a1(tools: 2, running: false) }
        XCTAssertFalse(zip(received.subagents, received.subagents.dropFirst()).contains { $0 == $1 }, "the Host sent a list that did not change")
        XCTAssertEqual(received.activity, [], "a client that declared `subagents` got `thread_activity`")
        let late = Received()
        let again = feed.subscribe(.pane("%1"), after: nil, have: nil, subagents: true) { late.add($0) }
        defer { again.cancel() }
        eventually("a new subscriber's open") { late.entries.count == 4 }
        XCTAssertEqual(late.subagents.last, a1(tools: 2, running: false), "an open did not send the whole list")
    }

    /// A client from before ADR 0131 (the released phone app) did not declare `subagents`: it gets the `thread_activity` items
    /// of ADR 0119, as a Host before ADR 0131 sent them, and no list.
    func testAClientWithoutSubagentsGetsThreadActivityAsBeforeAndNoList() throws {
        let parent = transcript("c-3o")
        try parent.append(ClaudeFile.line("user", "go") + ClaudeFile.toolUse("toolu_A", "Agent", input: #"{"prompt":"look"}"#)
                          + ClaudeFile.toolResult("toolu_A", "Async agent launched successfully. agentId: a1"))
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        let child = ClaudeFile(url: subagents.appendingPathComponent("agent-a1.jsonl"))
        try child.append(ClaudeFile.line("user", "look") + ClaudeFile.toolUse("t1", "Bash", input: #"{"command":"make test"}"#))
        try Data(#"{"toolUseId":"toolu_A","description":"look around"}"#.utf8).write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-3o", file: parent))
        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        let running = ThreadActivity(thread: "a1", tools: 0, now: .init(tool: "Bash", summary: "make test"))
        eventually("the running tool") { received.activity.last == running }

        try child.append(ClaudeFile.toolResult("t1", "done") + ClaudeFile.toolUse("t2", "Read", input: #"{"file_path":"/tmp/a"}"#))
        let next = ThreadActivity(thread: "a1", tools: 1, now: .init(tool: "Read", summary: "/tmp/a"))
        eventually("a tool done and the next one running") { received.activity.last == next }
        try child.append(ClaudeFile.toolResult("t2", "done"))
        let idle = ThreadActivity(thread: "a1", tools: 2)
        eventually("idle") { received.activity.last == idle }
        XCTAssertEqual(received.activity, [running, next, idle], "an item for each change, and only for a change")

        try parent.append(ClaudeFile.notice(taskID: "a1"))
        eventually("the notice") { received.entries.last?.entry.notice?.taskID == "a1" }
        try child.append(ClaudeFile.toolUse("t3", "Bash", input: "{}"))
        Thread.sleep(forTimeInterval: 1.5) // absence: the Host sends nothing, so there is nothing to wait for
        XCTAssertEqual(received.activity, [running, next, idle], "a thread whose task ended still sent its activity")
        XCTAssertEqual(received.subagents, [], "a client that did not declare `subagents` got the list")

        let late = Received()
        let again = feed.subscribe(.pane("%1"), after: nil, have: nil) { late.add($0) }
        defer { again.cancel() }
        eventually("a new subscriber's open") { late.entries.count == 4 }
        XCTAssertEqual(late.activity, [], "an open sent the activity of a thread that ended")
    }

    func testAnOpenGivesAClientWithoutSubagentsTheActivityOfEachRunningSubagentOfThePane() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let (parent, child) = try launched("c-3p", at: t0)
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        try child.append(ClaudeFile.stamped(ClaudeFile.toolUse("toolu_B", "Agent", input: #"{"prompt":"dig"}"#), t0.addingTimeInterval(2)))
        try ClaudeFile(url: subagents.appendingPathComponent("agent-b2.jsonl")).append(ClaudeFile.stamped(ClaudeFile.line("user", "dig"), t0.addingTimeInterval(3)))
        try ClaudeFile.meta(call: "toolu_B", description: "dig deeper", parent: "a1").write(to: subagents.appendingPathComponent("agent-b2.meta.json"))
        let feed = feed(following: parent, "c-3p")
        let (warm, warmed) = subscribe(feed, subagents: true)
        defer { warm.cancel() }
        eventually("both sub-agents in the list") { warmed.subagents.last?.count == 2 }

        let (subscription, received) = subscribe(feed)
        defer { subscription.cancel() }
        eventually("the open") { !received.entries.isEmpty }
        XCTAssertEqual(received.activity, [ThreadActivity(thread: "a1", tools: 0, now: .init(tool: "Agent", summary: "dig"))],
                       "an open did not give the running sub-agent of the Pane, or gave a nested one")
        XCTAssertEqual(received.subagents, [])
    }

    func testASubagentWhoseCallHasAResultThatIsNotALaunchDoesNotRun() throws {
        let parent = transcript("c-4")
        try parent.append(ClaudeFile.line("user", "go") + ClaudeFile.toolUse("toolu_A", "Agent", input: #"{"prompt":"look"}"#)
                          + ClaudeFile.toolResult("toolu_A", "It found 3 callers."))
        let subagents = parent.url.deletingPathExtension().appendingPathComponent("subagents")
        try ClaudeFile(url: subagents.appendingPathComponent("agent-a1.jsonl")).append(ClaudeFile.toolUse("t1", "Bash", input: "{}"))
        try Data(#"{"toolUseId":"toolu_A","description":"look around"}"#.utf8).write(to: subagents.appendingPathComponent("agent-a1.meta.json"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-4", file: parent))
        let (subscription, received) = subscribe(feed, subagents: true)
        defer { subscription.cancel() }
        eventually("the list") { received.running("a1") != nil }
        XCTAssertEqual(received.subagents.last, [Subagent(thread: "a1", title: "look around", name: "Claude Code", running: false)])
    }

    func testASubagentOfAParentWhoseTranscriptIsOutsideTheFolderIsFoundFromThePathThePaneRecorded() throws {
        let parent = ClaudeFile(url: try temporaryFolder(self).appendingPathComponent("elsewhere/c-2.jsonl"))
        try parent.append(ClaudeFile.line("user", "go") + ClaudeFile.agentCall("toolu_B"))
        let child = ClaudeFile(url: parent.url.deletingPathExtension().appendingPathComponent("subagents/agent-b1.jsonl"))
        try child.append(ClaudeFile.line("user", "look"))
        let feed = ConversationFeed(roots: roots)
        feed.update(snapshot(conversation: "c-2", file: parent))

        let received = Received()
        let thread = feed.subscribe(.thread(id: "b1", kind: .claude, parent: "c-2"), after: nil, have: nil) { received.add($0) }
        defer { thread.cancel() }
        eventually("the thread's Entry") { received.entries.count == 1 }
        XCTAssertEqual(received.entries.map(\.entry.text), ["look"])
    }
}
