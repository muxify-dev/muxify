import AppKit
import Darwin
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// `LocalEnvironmentLink` on a throwaway tmux server.
@MainActor
final class LocalEnvironmentLinkTests: XCTestCase {
    private var directory: URL!
    private var server: TmuxServer!
    private var saved: [String: String?] = [:]
    private var socket: String { directory.appendingPathComponent("s").path }

    override func setUpWithError() throws {
        let tmux = try requireTmux()
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxl-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
        let start = Process()
        start.executableURL = URL(fileURLWithPath: tmux)
        start.arguments = ["-S", socket, "-f", "/dev/null", "new-session", "-d", "-s", "work", "-x", "80", "-y", "24",
                           "-c", "/tmp", "exec sleep 600"]
        start.environment = ProcessInfo.processInfo.environment.filter { $0.key != "TMUX" && $0.key != "TMUX_PANE" }
        try start.run()
        start.waitUntilExit()
        XCTAssertEqual(start.terminationStatus, 0, "the throwaway server did not start")
        server = TmuxServer(socketPath: socket, configPath: "/dev/null")
    }

    override func tearDown() async throws {
        if let server, FileManager.default.fileExists(atPath: socket),
           let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
            _ = try? server.run(["kill-server"])
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// With `readsWhole` false, the publisher makes no whole read each 5 s, so only changes read the server.
    private func link(readsWhole: Bool = true) -> LocalEnvironmentLink {
        let topics = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path],
                                                   home: "/nonexistent"))
        let link = LocalEnvironmentLink(topics: topics, server: server,
                                        wholeReadTicks: readsWhole ? EnvironmentPublisher.ticksPerWholeRead : .max)
        addTeardownBlock { @MainActor in
            link.retire(flushing: [], edits: [])
            link.cleanup()
        }
        return link
    }

    /// A `changed` for a change of a Session comes with the publisher's read that found it, so the store need not read
    /// the server again.
    func testAChangedCarriesTheReadThatFoundTheChange() async throws {
        let link = link()
        let log = Reads()
        let subscription = link.subscribe { event in
            guard case .changed(let read) = event else { return }
            log.names.append(read?.snapshot.windows.map(\.name))
        }
        defer { subscription.cancel() }
        try link.connect()
        await eventually("the link sent no changed for its first read") { !log.names.isEmpty }
        await settled("the link kept sending changes") { log.names }
        log.names = []

        try server.run(["rename-window", "-t", "work", "renamed"])

        await eventually("no changed came with the new name: \(log.names)") { log.names.contains(["renamed"]) }
        await settled("the link kept sending changes") { log.names }
        XCTAssertFalse(log.names.contains(nil), "a changed came without its read: \(log.names)")
    }

    /// `ps` can wait until every program that starts on this Mac runs, and the store shows no Session before its first
    /// read ends.
    func testTheFirstReadGetsTheCommandLinesWithoutPs() async throws {
        let bin = directory.appendingPathComponent("bin", isDirectory: true), ran = directory.appendingPathComponent("ps-ran")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "#!/bin/sh\ntouch '\(ran.path)'\n".write(to: bin.appendingPathComponent("ps"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("ps").path)
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        saved["PATH"] = path
        setenv("PATH", bin.path + ":" + path, 1)
        // tmux answers new-session before the Pane's program runs.
        await eventually("the Pane does not run sleep") {
            (try? server.run(["display-message", "-p", "-t", "work", "#{pane_current_command}"]))?.hasPrefix("sleep") == true
        }
        let link = link()
        try link.connect()

        let snapshot = try await link.snapshot(updating: PaneCommandLines())

        let pane = try XCTUnwrap(snapshot.panes.first)
        XCTAssertEqual(snapshot.commandLines[pane], "sleep 600")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "the read ran ps")
    }

    /// The store shows a change of a Session from the one read that the link's publisher made for it, and reads the
    /// server no more itself. The count is of `list-windows`, which on this Mac only a read of the Sessions runs.
    func testAChangeOfASessionCostsOneReadOfTheServerAndItsCheck() async throws {
        // No whole read: under load one could fall in the count.
        let link = link(readsWhole: false)
        let store = WorkspaceStore(configStore: ConfigStore(path: directory.appendingPathComponent("config.yaml").path),
                                   defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        // A fixed name: tmux's automatic name would change with what runs in the Pane.
        _ = try server.run(["rename-window", "-t", "work", "shell"])
        _ = try server.run(["set-hook", "-g", "after-list-windows", "set -gF @reads '#{e|+:#{?@reads,#{@reads},0},1}'"])
        let server = self.server!
        func reads() -> Int { Int((try? server.run(["show-option", "-gqv", "@reads"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0 }
        store.startLinkForTesting()
        // The Terminal's Client: until a read finds the Client that the marker names, the publisher looks each second.
        link.updateLocalClient(try await attachTerminal(to: "work"))
        await eventually("the store does not show the Session: \(store.windows.map(\.name))") { store.windows.map(\.name) == ["shell"] }
        await settled("the reads did not stop after the start") { Array(repeating: 0, count: reads()) }
        let before = reads()

        // A Topic option makes one notification, of the format subscription, where a new name makes two.
        try server.run(["set-option", "-t", "work", "@muxify_topic", "ship"])

        await eventually("the store does not show the Topic: \(store.windows.map(\.topicID))") { store.windows.first?.topicID == "ship" }
        let after = await settled("the reads did not stop after the change", quiet: 1.3) {
            Array(repeating: 0, count: reads())
        }.count
        // The second read is the publisher's check one subscription check later: tmux tells of no change back to the
        // state of its last check, such as an option unset and set again within a second.
        XCTAssertEqual(after - before, 2, "one change cost \(after - before) reads, not the read that found it and its check")
    }

    /// A Terminal's tmux Client attaches to `session` on a pty, as Ghostty's does.
    private func attachTerminal(to session: String) async throws -> TmuxClient {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", try XCTUnwrap(server.binary), "-u", "-S", socket, "attach-session", "-t", session]
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "TMUX" && $0.key != "TMUX_PANE" }
            .merging(["TERM": "xterm-256color"]) { $1 }
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        addTeardownBlock { if process.isRunning { process.terminate() } }
        let server = self.server!
        var client: TmuxClient?
        await eventually("the Terminal did not attach", timeout: 8) {
            let lines = (try? server.run(["list-clients", "-F", "#{client_control_mode} #{client_pid} #{client_tty} #{session_id} #{window_id}"])) ?? ""
            client = lines.split(separator: "\n").compactMap { line -> TmuxClient? in
                let fields = line.split(separator: " ").map(String.init)
                guard fields.count == 5, fields[0] == "0", let pid = Int(fields[1]) else { return nil }
                return TmuxClient(tty: fields[2], sessionID: fields[3], windowID: fields[4], pid: pid)
            }.first
            return client != nil
        }
        return try XCTUnwrap(client)
    }

    /// The Window names of the read that came with each `changed`, or nil for a `changed` without one.
    @MainActor
    private final class Reads {
        var names: [[String]?] = []
    }
}
