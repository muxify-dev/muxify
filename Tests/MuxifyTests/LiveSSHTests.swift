import XCTest
import Darwin
@testable import MuxifyCore
import MuxifyTestSupport

/// Opt-in smoke test of the real SSH lanes on a Linux/macOS host. Its tmux
/// server is isolated under a unique remote temp directory, not the user's.
@MainActor
final class LiveSSHTests: XCTestCase {
    /// The App Window's connection, its control client, and what that said.
    @MainActor
    private final class Attached {
        let connection: TmuxConnection
        let source: any PaneSource
        var events: [PaneSourceEvent] = []

        init(_ connection: TmuxConnection) {
            self.connection = connection
            source = connection.paneSource(newSession: nil, picksLatestSession: true, scheduler: SystemScheduler.shared)
            source.onEvent = { [unowned self] in events.append($0) }
            source.show(nil, columns: 80, rows: 24)
        }

        func stop() {
            source.close()
            connection.retire()
        }

        var layouts: Int { events.filter { if case .layout = $0 { true } else { false } }.count }
        var lostLinks: Int { events.filter { if case .linkLost = $0 { true } else { false } }.count }
    }

    func testRemoteAttachmentCommandsEventsAndReconnect() throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["MUXIFY_SSH_TEST_HOST"], let username = env["MUXIFY_SSH_TEST_USER"] else {
            throw XCTSkip("Set MUXIFY_SSH_TEST_HOST and MUXIFY_SSH_TEST_USER to test a real SSH host")
        }
        let environment = RemoteEnvironment(
            name: "Live test", host: host, username: username,
            port: env["MUXIFY_SSH_TEST_PORT"].flatMap(Int.init),
            identityFile: env["MUXIFY_SSH_TEST_IDENTITY"]
        )
        let directory = try TestDirectory()
        defer { withExtendedLifetime(directory) {} }
        let root = "/tmp/muxify-live-" + UUID().uuidString.lowercased()
        let runner = CommandRunner()
        var rawOptions = ["-l", username,
                          "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                          "-o", "PreferredAuthentications=publickey", "-o", "PasswordAuthentication=no",
                          "-o", "KbdInteractiveAuthentication=no", "-o", "ConnectTimeout=10"]
        if let key = environment.identityFile { rawOptions += ["-i", key, "-o", "IdentitiesOnly=yes"] }
        if let port = environment.port { rawOptions += ["-p", String(port)] }
        func raw(_ script: String) throws -> String {
            try runner.run(CommandInvocation(executable: "/usr/bin/ssh", arguments: rawOptions + [
                "--", host, "exec /bin/sh -c " + Tmux.shellQuote(script),
            ]))
        }
        // Auth/host verification must already work without prompts for this
        // automated test. Never approve a new host key or change user setup.
        _ = try raw("mkdir -m 700 " + Tmux.shellQuote(root))
        let prefix = "export TMUX_TMPDIR=" + Tmux.shellQuote(root) + " LC_ALL=C; unset TMUX TMUX_PANE; "
        let isolatedCommand = "exec env TMUX_TMPDIR=" + Tmux.shellQuote(root) + " LC_ALL=C "
        // The connection attaches to a Session of the user's and starts none by itself.
        _ = try raw(prefix + "tmux -f /dev/null new-session -d -s main -c \"$HOME\"")
        defer {
            _ = try? raw(prefix + "tmux kill-server 2>/dev/null; "
                         + "rm -f \"$TMUX_TMPDIR/tmux-$(id -u)/default\"; "
                         + "rmdir \"$TMUX_TMPDIR/tmux-$(id -u)\" \"$TMUX_TMPDIR\"")
        }
        // Keep production SSH options and scripts intact; isolate remote tmux
        // and use a disposable TCP pipe to simulate losing just our connection.
        let proxyPIDFile = directory.url.appendingPathComponent("proxy.pid")
        let proxyScript = "printf '%%s\\n' \"$$\" > " + Tmux.shellQuote(proxyPIDFile.path)
            + "; exec /usr/bin/nc \"$0\" \"$1\""
        let proxyOption = "ProxyCommand=/bin/sh -c " + Tmux.shellQuote(proxyScript) + " %h %p"
        let shim = directory.url.appendingPathComponent("ssh")
        try """
        #!/bin/bash
        args=("$@")
        last=$((${#args[@]} - 1))
        if [[ "${args[last]}" == "exec /bin/sh -c "* ]]; then
            args[last]=\(Tmux.shellQuote(isolatedCommand))"${args[last]#exec }"
        fi
        for arg in "$@"; do
            if [[ "$arg" == "-M" || "$arg" == "ControlMaster=auto" ]]; then
                args=("-o" \(Tmux.shellQuote(proxyOption)) "${args[@]}")
                break
            fi
        done
        exec /usr/bin/ssh "${args[@]}"

        """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)

        func connect() throws -> Attached {
            Attached(try TmuxConnection(environment: environment, sshExecutable: shim.path))
        }
        func ready(_ attached: Attached) throws -> TmuxSnapshot {
            var value: TmuxSnapshot?
            var lastError: Error?
            // The unwrap below reports a timeout, with what the server said.
            eventually("", timeout: 30, fail: ignoreTheTimeout) {
                do { value = try attached.connection.snapshot() } catch { lastError = error }
                return value != nil
            }
            return try XCTUnwrap(value, "Last error: \(String(describing: lastError)); events: \(attached.events)")
        }
        let attached = try connect()
        let connection = attached.connection
        defer { attached.stop() }
        let initial = try ready(attached)
        let main = try XCTUnwrap(initial.windows.first)
        let tty = try XCTUnwrap(initial.ownClientTTY)
        XCTAssertEqual(initial.windows.count, 1)
        XCTAssertEqual(main.sessionName, "main")
        XCTAssertEqual(main.path, initial.homeDirectory)
        XCTAssertNotEqual(initial.clients.first { $0.name == tty }?.pid, 0)
        XCTAssertTrue(main.isRemote)
        if env["MUXIFY_SSH_TEST_REQUIRE_AGENT"] == "1" {
            // A custom update-environment may omit the per-Session override;
            // Panes then inherit the server's global environment instead.
            let sessionSocket = try? connection.run(["show-environment", "-t", main.sessionID, "SSH_AUTH_SOCK"])
            let value = try (sessionSocket ?? connection.run(["show-environment", "-g", "SSH_AUTH_SOCK"]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertTrue(value.hasPrefix("SSH_AUTH_SOCK="))
            let socket = String(value.dropFirst("SSH_AUTH_SOCK=".count))
            _ = try raw("test -S " + Tmux.shellQuote(socket)
                         + " && SSH_AUTH_SOCK=" + Tmux.shellQuote(socket) + " /usr/bin/ssh-add -l >/dev/null")
        }

        let events = TmuxEvents()
        var notificationCount = 0
        events.onEvent = { _ in notificationCount += 1 }
        events.follow(client: tty, session: main.sessionID)
        events.start(invocation: connection.invocation)
        defer { events.stop() }
        try eventually("the Listener's control Client did not attach") {
            try connection.snapshot().clients.contains { $0.isControl && $0.name != tty }
        }
        let beforeMutation = notificationCount

        let name = "literal ' ; $(echo wrong) 😃"
        let windowID = try connection.run(["new-window", "-d", "-P", "-F", "#{window_id}",
                                           "-t", "\(main.sessionID):", "-n", name])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try connection.run(["switch-client", "-c", tty, "-t", "\(main.sessionID):\(windowID)"])
        let stored = StoredBrowser(tabURLs: ["http://\(host):3000", "https://example.com"], activeTab: 1, layout: PanelLayout(shown: .both))
        _ = try connection.run(stored.setOptionArgs(windowID: windowID))
        let paneID = try connection.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", windowID, "exec /bin/sleep 120"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try connection.run(["set-option", "-pq", "-t", paneID, Tmux.agentOption, "claude",
                                 ";", "set-option", "-pq", "-t", paneID, Tmux.agentStatusOption, "blocked"])
        let updated = try connection.snapshot()
        XCTAssertEqual(updated.windows.first { $0.id == windowID }?.name, name)
        XCTAssertEqual(updated.windows.first { $0.id == windowID }?.storedBrowser, stored)
        XCTAssertEqual(updated.clients.first { $0.name == tty }?.windowID, windowID)
        XCTAssertEqual(updated.agents.first { $0.paneID == paneID }?.status, .blocked)
        eventually("the mutations sent no notification") { notificationCount > beforeMutation }

        let other = try connection.run(["new-session", "-d", "-s", "other", "-P", "-F", "#{session_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try connection.run(["switch-client", "-c", tty, "-t", other])
        XCTAssertEqual(try connection.snapshot().clients.first { $0.name == tty }?.sessionID, other)
        // The Listener follows the Terminal's Client there on its `%client-session-changed`.
        try eventually("the Listener did not follow the Terminal's Client") {
            try connection.snapshot().clients.first { $0.isControl && $0.name != tty }?.sessionID == other
        }
        XCTAssertEqual(try connection.snapshot().clients.first { $0.isControl && $0.name != tty }?.sessionID, other,
                       "the Listener sits in the Session that the Terminal shows")
        XCTAssertFalse(try connection.snapshot().windows.contains { $0.sessionName == EnvironmentPublisher.leftoverWatchSession })
        _ = try connection.run(["rename-window", "-t", windowID, "renamed"])
        let disposable = try connection.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", "\(main.sessionID):"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try connection.run(["kill-window", "-t", disposable])
        XCTAssertEqual(try connection.snapshot().windows.first { $0.id == windowID }?.name, "renamed")
        XCTAssertFalse(try connection.snapshot().windows.contains { $0.id == disposable })

        // The listener still runs over the master, as in the app: the read after the Client's end must end it.
        XCTAssertTrue(events.isRunning)
        _ = try connection.run(["detach-client", "-t", tty])
        eventually("the source did not end") { attached.events.contains(.ended(reason: nil)) }
        let remote = try XCTUnwrap(connection.remote)
        let survivors = remote.snapshot(reported: try runner.run(remote.closingInvocation(), timeout: 10))
        XCTAssertEqual(survivors?.windows.first { $0.id == windowID }?.name, "renamed")
        events.stop()
        attached.stop()
        XCTAssertThrowsError(try runner.run(remote.command(["list-sessions"]), timeout: 3)) {
            guard case .failed(let status, _) = $0 as? TmuxError else { return XCTFail("Expected master-only SSH, got \($0)") }
            XCTAssertEqual(status, 255)
        }
        XCTAssertNoThrow(try raw(prefix + "tmux has-session -t '=main'"))

        let reconnected = try connect()
        defer { reconnected.stop() }
        let restored = try ready(reconnected)
        XCTAssertEqual(restored.windows.first { $0.id == windowID }?.storedBrowser, stored)
        XCTAssertEqual(restored.agents.first { $0.paneID == paneID }?.status, .blocked)
        XCTAssertNotEqual(restored.windows.first?.sourceID, initial.windows.first?.sourceID)

        // Drop only this test's TCP pipe: no VM restart, firewall changes or
        // interference with other SSH connections. tmux must remain running.
        let shown = reconnected.layouts
        let proxyPID = try XCTUnwrap(Int32(try String(contentsOf: proxyPIDFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(proxyPID, SIGTERM), 0)
        eventually("the source did not hear of the lost link", timeout: 30) { reconnected.lostLinks > 0 }
        eventually("the source did not attach again", timeout: 30) { reconnected.layouts > shown }
        XCTAssertNoThrow(try raw(prefix + "tmux has-session -t '=main'"))

        let recovered = try ready(reconnected)
        XCTAssertEqual(recovered.windows.first { $0.id == windowID }?.storedBrowser, stored)
        XCTAssertEqual(recovered.agents.first { $0.paneID == paneID }?.status, .blocked)
        // Another App Window owns a different master/client on this same host.
        // Retiring the first must not remove the sibling's marker or transport.
        let sibling = try connect()
        defer { sibling.stop() }
        let siblingSnapshot = try ready(sibling)
        XCTAssertNotEqual(siblingSnapshot.ownClientTTY, recovered.ownClientTTY)
        // The quit path must finish background retirement/file cleanup while
        // leaving tmux and its Browser state available for another attachment.
        let cleanup = ConnectionCleanup()
        let shutDown = expectation(description: "background SSH shutdown")
        let flushed = reconnected.connection
        cleanup.run(retire: { flushed.retire(flushing: [stored.setOptionArgs(windowID: windowID)]) },
                    closeSurface: { reconnected.source.close() },
                    cleanup: { flushed.cleanup() })
        cleanup.whenFinished { shutDown.fulfill() }
        wait(for: [shutDown], timeout: 8)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(flushed.remote).directory.path))
        XCTAssertEqual(try sibling.connection.snapshot().ownClientTTY, siblingSnapshot.ownClientTTY)
        XCTAssertNoThrow(try sibling.connection.run(["has-session", "-t", "=main"]))
        XCTAssertNoThrow(try raw(prefix + "tmux has-session -t '=main'"))
        XCTAssertEqual(try raw(prefix + "tmux show-option -wqv -t " + Tmux.shellQuote(windowID) + " " + Tmux.tabsOption)
            .trimmingCharacters(in: .whitespacesAndNewlines), stored.tabURLs.joined(separator: " "))
        print("Live SSH passed on \(username)@\(host): attach, snapshots, client targeting, events, Browser/Agent state, mutations, detach, connection loss, reconnect and independent background shutdown")
    }
}
