#if canImport(Darwin)
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// Reads the processes of the Panes of a throwaway tmux server. On Linux the rows come from `PaneCommandLines.script`.
final class PaneProcessesTests: DescriptorCheckedTestCase {
    private var directory: URL!
    private var server: TmuxServer!
    private var saved: [String: String?] = [:]
    private var socket: String { directory.appendingPathComponent("s").path }

    override func setUpWithError() throws {
        _ = try requireTmux()
        directory = URL(fileURLWithPath: "/tmp/mxt-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = TmuxServer(socketPath: socket, configPath: "/dev/null")
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
    }

    override func tearDownWithError() throws {
        if let actual = try? server?.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
            _ = try? server.run(["kill-server"])
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// The terminal of a new Session's Pane that runs `command`.
    private func terminal(running command: String) throws -> String {
        try server.run(["new-session", "-d", "-P", "-F", "#{pane_tty}", "-x", "80", "-y", "24", command])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Row: Equatable {
        let pid, group, foreground, terminal, line: String
        var leads: Bool { pid == group && group == foreground }
    }

    private func rows(on terminals: [String]) -> [Row] {
        (PaneProcesses.rows(on: terminals) ?? "").split(separator: "\n").compactMap { text in
            let fields = text.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true).map(String.init)
            return fields.count == 5 ? Row(pid: fields[0], group: fields[1], foreground: fields[2], terminal: fields[3], line: fields[4].trimmingCharacters(in: .whitespaces)) : nil
        }
    }

    func testEachProgramOfAPaneHasItsRowWithItsWholeCommandLine() throws {
        let tty = try terminal(running: "sleep 599 & exec -a 'my \"tool\"\tone\ntwo é' sleep 600")
        // Until each program starts, its row is the shell's, whose line names both.
        eventually("not the two programs: \(rows(on: [tty]))") {
            self.rows(on: [tty]).filter { $0.line.contains(" 599") != $0.line.contains(" 600") }.count == 2
        }
        let read = rows(on: [tty])
        let main = try XCTUnwrap(read.first { $0.line.contains(" 600") }), job = try XCTUnwrap(read.first { $0.line.contains(" 599") })
        XCTAssertEqual(main.line, "my \"tool\"\\011one\\012two é 600")
        XCTAssertTrue(main.leads)
        XCTAssertEqual(job.line, "sleep 599")
        XCTAssertFalse(job.leads)
        XCTAssertEqual(Set(read.map(\.terminal)), [String(tty.dropFirst("/dev/".count))])
    }

    func testOnlyTheTerminalsAskedForAreRead() throws {
        let one = try terminal(running: "exec sleep 601"), other = try terminal(running: "exec sleep 602")
        eventually("the programs did not start") { Set(self.rows(on: [one, other]).map(\.line)) == ["sleep 601", "sleep 602"] }
        XCTAssertEqual(rows(on: [one]).map(\.line), ["sleep 601"])
        XCTAssertEqual(rows(on: [one, directory.appendingPathComponent("gone").path]).map(\.line), ["sleep 601"], "a closed terminal cost the others their rows")
        XCTAssertEqual(rows(on: []), [])
    }

    /// The kernel tells a user nothing about `top`, which runs as root, so `ps` must read it.
    func testAProgramThatRunsAsAnotherUserHasItsRowToo() throws {
        let tty = try terminal(running: "exec /usr/bin/top -s 60")
        eventually("no row for top: \(rows(on: [tty]))") { self.rows(on: [tty]).first?.line == "/usr/bin/top -s 60" }
        XCTAssertEqual(rows(on: [tty]).map(\.leads), [true])
    }
}
#endif
