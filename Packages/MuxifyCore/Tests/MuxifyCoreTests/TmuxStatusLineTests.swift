import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What an earlier Muxify left on a tmux server, as the tests set it up: `session` with a `status off` that it marked,
/// its hooks, and `terminal`, the pid of its Terminal's Client, in its list.
func leaveStatusLineHidden(in session: String, terminal: Int, run: ([String]) throws -> String) throws {
    _ = try run(["set-option", "-t", session, "status", "off"])
    _ = try run(["set-option", "-t", session, TmuxStatusLine.marker, "1"])
    _ = try run(["set-option", "-g", TmuxStatusLine.terminals, " \(terminal) "])
    for hook in TmuxStatusLine.hooks {
        _ = try run(["set-hook", "-g", "\(hook)[\(TmuxStatusLine.hookIndex)]",
                     "if-shell -F \"#{\(TmuxStatusLine.marker)}\" { set-option status off }"])
    }
}

/// The script that gives an earlier Muxify's status line back, against a throwaway tmux server.
final class TmuxStatusLineTests: XCTestCase {
    private var directory: URL!
    private var socket: String { directory.appendingPathComponent("s").path }
    private var tmux: String!

    override func setUpWithError() throws {
        let binary = try requireTmux()
        directory = URL(fileURLWithPath: "/tmp/mxsl-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tmux = [binary, "-u", "-S", socket, "-f", "/dev/null"].map(Tmux.shellQuote).joined(separator: " ")
        _ = try run(["new-session", "-d", "-s", "work"])
        _ = try run(["new-session", "-d", "-s", "own"])
    }

    override func tearDownWithError() throws {
        if let actual = try? run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
            _ = try? run(["kill-server"])
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testItGivesBackOnlyWhatMuxifyHidAndASecondRunChangesNothing() throws {
        try leaveStatusLineHidden(in: "=work:", terminal: 1, run: run)
        _ = try run(["set-option", "-t", "=own:", "status", "off"])
        _ = try run(["set-hook", "-g", "client-attached[0]", "display-message mine"])

        for round in 1...2 {
            try giveBack(unlessATerminalIsAttached: true)
            XCTAssertEqual(try run(["show-options", "-qv", "-t", "=work:", "status"]), "", "round \(round)")
            XCTAssertEqual(try run(["show-options", "-qv", "-t", "=work:", TmuxStatusLine.marker]), "")
            XCTAssertEqual(try run(["show-options", "-qv", "-t", "=own:", "status"]), "off\n", "the user's own status off stays")
            XCTAssertEqual(try run(["show-options", "-gqv", TmuxStatusLine.terminals]), "")
            let hooks = try run(["show-hooks", "-g", "client-attached"]) + run(["show-hooks", "-g", "client-session-changed"])
            XCTAssertFalse(hooks.contains("[77]"), hooks)
            XCTAssertTrue(hooks.contains("client-attached[0]"), "the user's hook stays")
        }
    }

    func testAHookOfTheUsersAtMuxifysIndexStays() throws {
        _ = try run(["set-hook", "-g", "client-attached[77]", "display-message mine"])
        try giveBack(unlessATerminalIsAttached: false)
        XCTAssertTrue(try run(["show-hooks", "-g", "client-attached"]).contains("client-attached[77]"))
    }

    /// An older Muxify on another Mac still draws its Terminal here, with the status line hidden.
    func testItWaitsWhileAListedTerminalIsAttachedUnlessAsked() throws {
        let client = Process(), input = Pipe()
        client.executableURL = URL(fileURLWithPath: "/bin/sh")
        client.arguments = ["-c", "exec \(tmux!) -C attach-session -t work"]
        client.environment = ProcessInfo.processInfo.environment.filter { !["TMUX", "TMUX_PANE"].contains($0.key) }
        client.standardInput = input
        client.standardOutput = FileHandle.nullDevice
        try client.run()
        defer {
            try? input.fileHandleForWriting.close()
            client.terminate()
        }
        eventually("the Client did not attach") { (try? run(["list-clients", "-F", "#{client_pid}"])) == "\(client.processIdentifier)\n" }
        try leaveStatusLineHidden(in: "=work:", terminal: Int(client.processIdentifier), run: run)

        try giveBack(unlessATerminalIsAttached: true)
        XCTAssertEqual(try run(["show-options", "-qv", "-t", "=work:", "status"]), "off\n")

        try giveBack(unlessATerminalIsAttached: false)
        XCTAssertEqual(try run(["show-options", "-qv", "-t", "=work:", "status"]), "")
    }

    private func giveBack(unlessATerminalIsAttached: Bool) throws {
        let script = TmuxStatusLine.givingBack(tmux: tmux, unlessATerminalIsAttached: unlessATerminalIsAttached)
        _ = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", script]))
    }

    private func run(_ arguments: [String]) throws -> String {
        let line = tmux + " " + arguments.map(Tmux.shellQuote).joined(separator: " ")
        return try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", "unset TMUX TMUX_PANE; " + line]))
    }
}
