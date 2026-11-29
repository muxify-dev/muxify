import XCTest
import MuxifyCore
import MuxifyTestSupport

/// The Extension's `muxify-approval.sh` with the built CLI, run as Claude Code runs it. Claude Code reads the decision
/// from the shell's output, so when the shell or Claude Code ends, nobody can take the decision: the hook must end too,
/// and the watchers must hear it, or a later "Allow once" wins for nothing.
final class ApprovalHookProcessTests: XCTestCase {
    private static let conversation = "5c1e9a20-3b4d-4e6f-8a9b-0c1d2e3f4a5b"
    private var root: URL!
    private var folders: ApprovalFolders!
    private var environment: [String: String] = [:]

    override func setUpWithError() throws {
        // A short name keeps the hook's socket path under its limit of 104 bytes.
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mxh-" + UUID().uuidString.prefix(8), isDirectory: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("muxify"), withDestinationURL: Self.cli)
        let state = root.appendingPathComponent("s").path
        var inherited = ProcessInfo.processInfo.environment
        inherited.removeValue(forKey: "TMUX")
        inherited.removeValue(forKey: "TMUX_PANE")
        environment = inherited.merging(["PATH": "\(bin.path):/usr/bin:/bin", "HOME": root.path, "XDG_STATE_HOME": state,
                                         "MUXIFY_RUNTIME_DIR": root.appendingPathComponent("r").path]) { $1 }
        folders = ApprovalFolders(environment: environment)
    }

    /// The CLI beside this test bundle: `muxify-app-cli` from the app's Xcode build, `muxify` from `swift test`.
    private static var cli: URL {
        #if os(macOS)
        let folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        #else
        let folder = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent()
        #endif
        let appCLI = folder.appendingPathComponent("muxify-app-cli")
        return FileManager.default.isExecutableFile(atPath: appCLI.path) ? appCLI : folder.appendingPathComponent("muxify")
    }

    private static var script: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/claude/muxify-approval.sh").path
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [ApprovalWatcher.Event] = []
        func add(_ event: ApprovalWatcher.Event) { lock.lock(); all.append(event); lock.unlock() }
        var opened: Int { lock.lock(); defer { lock.unlock() }; return all.filter { if case .opened = $0 { true } else { false } }.count }
        var closed: [ApprovalClosed.By] { lock.lock(); defer { lock.unlock() }; return all.compactMap { if case .closed(let c, _) = $0 { c.by } else { nil } } }
    }

    /// Starts `arguments` with the payload on its standard input once a watcher shows the conversation, and waits for the
    /// offer. The watcher's stop at the end lets go of a hook that is still waiting.
    private func offered(_ arguments: [String], events: Events) throws -> Process {
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        addTeardownBlock { watcher.stop() }
        watcher.show(Self.conversation, .watch)
        // The watcher holds its presence once its queue has run the show.
        _ = watcher.offers(of: Self.conversation)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        addTeardownBlock { [output] in try? output.fileHandleForReading.close() }
        let payload = #"{"session_id":"\#(Self.conversation)","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"touch x"}}"#
        input.fileHandleForWriting.write(Data(payload.utf8))
        try input.fileHandleForWriting.close()
        eventually("the offer") { events.opened == 1 }
        return process
    }

    /// A home or a state folder too long for a Unix socket path still gets its card: the hook and the watcher meet in
    /// the short folder that only `MUXIFY_RUNTIME_DIR` changes.
    func testAHomeTooLongForASocketStillReachesTheWatcher() throws {
        let long = root.appendingPathComponent(String(repeating: "h", count: 110), isDirectory: true)
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        environment["HOME"] = long.path
        environment["XDG_STATE_HOME"] = long.appendingPathComponent(".local/state").path
        folders = ApprovalFolders(environment: environment)
        let events = Events()
        let hook = try offered([Self.script], events: events)
        XCTAssertEqual(events.opened, 1)
        hook.terminate()
    }

    /// Claude Code ends the hook at its timeout, or after Esc, with a signal to the shell that it started.
    func testTheHookEndsWhenItsShellIsKilled() throws {
        let events = Events()
        let shell = try offered([Self.script], events: events)
        kill(shell.processIdentifier, SIGKILL)
        eventually("the hook ended as interrupted", timeout: 3) { events.closed == [.interrupt] }
    }

    /// Claude Code itself ends, and the shell of the hook is left waiting for the CLI.
    func testTheHookEndsWhenTheAgentThatRunsItEnds() throws {
        let events = Events()
        // The `exit` after the hook keeps this shell from becoming the hook's shell, as Claude Code stays its parent.
        let agent = try offered(["-c", #"/bin/sh "$0"; exit $?"#, Self.script], events: events)
        kill(agent.processIdentifier, SIGKILL)
        eventually("the hook ended as interrupted", timeout: 3) { events.closed == [.interrupt] }
    }
}
