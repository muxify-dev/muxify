import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// How the App Window attaches to a Remote Environment: the SSH master or the sign-in, the script that picks or makes
/// the Window, then the control client. A fake `ssh` runs each command on a throwaway tmux server of the test's own.
@MainActor
final class RemoteAttachTests: XCTestCase {
    private var host: TestRemoteHost!
    private var connection: TmuxConnection!
    private var source: (any PaneSource)?
    private var events: [PaneSourceEvent] = []

    override func setUp() async throws {
        host = try TestRemoteHost()
        let ssh = host.root.url.appendingPathComponent("ssh")
        // `mode` is how the host answers a sign-in that asks nothing; `signed-in` says that the user signed in.
        let mode = host.root.url.appendingPathComponent("mode").path
        let signedIn = host.root.url.appendingPathComponent("signed-in").path
        try """
        #!/bin/sh
        unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME
        export TMUX_TMPDIR=\(Tmux.shellQuote(host.root.url.path)) HOME=\(Tmux.shellQuote(host.home.path))
        export PATH=\(Tmux.shellQuote(host.bin.path)):/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
        mode=$(cat \(Tmux.shellQuote(mode)) 2>/dev/null)
        [ -e \(Tmux.shellQuote(signedIn)) ] && mode=
        master= operation= signs=
        for arg do
            case "$arg" in
                -O) operation=1 ;;
                -M) master=1 ;;
                ControlMaster=auto) signs=1 ;;
            esac
            command=$arg
        done
        if [ -n "$operation" ]; then [ -z "$mode" ]; exit; fi
        if [ -n "$signs" ]; then : > \(Tmux.shellQuote(signedIn)); exec cat >/dev/null; fi
        if [ -n "$master" ]; then
            case "$mode" in
                signin) echo 'user@host: Permission denied (publickey).' >&2; exit 255 ;;
                refused) echo 'ssh: connect to host unused port 22: Connection refused' >&2; exit 255 ;;
            esac
            exec cat >/dev/null
        fi
        exec /bin/sh -c "$command"

        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        connection = try TmuxConnection(environment: RemoteEnvironment(name: "test", host: "unused", username: "unused"),
                                        sshExecutable: ssh.path)
    }

    override func tearDown() async throws {
        source?.close()
        connection?.retire()
        source = nil
        connection = nil
        host = nil
    }

    func testStartASessionWithNoServerMakesItInItsFolderAndAttaches() async throws {
        let project = host.home.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        attach(newSession: .init(name: "project", folder: project.path))
        await eventually("no Panes of the new Session: \(events)") { shownLayout }

        XCTAssertEqual(try lines("list-sessions", "#{session_name}"), ["project"])
        XCTAssertEqual(URL(fileURLWithPath: try lines("list-panes", "#{pane_current_path}")[0]).resolvingSymlinksInPath(),
                       project.resolvingSymlinksInPath())
        XCTAssertEqual(try lines("list-clients", "#{client_control_mode}"), ["1"])
        XCTAssertEqual(windowsSaid, try lines("list-windows", "#{window_id}"))
    }

    func testStartASessionWithTheNameOfASessionGoesToItAndMakesNone() async throws {
        _ = try host.raw(["new-session", "-d", "-s", "project", "/bin/sh"])
        _ = try host.raw(["new-session", "-d", "-s", "other", "/bin/sh"])

        attach(newSession: .init(name: "project", folder: host.home.path))
        await eventually("no Panes: \(events)") { shownLayout }

        XCTAssertEqual(try lines("list-sessions", "#{session_name}").sorted(), ["other", "project"])
        XCTAssertEqual(try lines("list-clients", "#{session_name}"), ["project"])
    }

    func testStartASessionInAFolderThatIsNotThereStartsItAsTmuxDoes() async throws {
        attach(newSession: .init(name: "lost", folder: host.home.appendingPathComponent("gone").path))
        await eventually("no Panes: \(events)") { shownLayout }
        XCTAssertEqual(try lines("list-sessions", "#{session_name}"), ["lost"])
    }

    func testAnAttachWithNoWindowGoesToTheSessionWithTheLatestActivity() async throws {
        _ = try host.raw(["new-session", "-d", "-s", "old", "/bin/sh"])
        _ = try host.raw(["new-session", "-d", "-s", "late", "/bin/sh"])
        let gone = try XCTUnwrap(WindowID(rawValue: "@99"))

        attach(window: gone)
        await eventually("no Panes: \(events)") { shownLayout }

        XCTAssertEqual(try lines("list-clients", "#{session_name}").count, 1)
        XCTAssertEqual(windowsSaid, try lines("list-clients", "#{window_id}"))
        XCTAssertEqual(try lines("list-sessions", "#{session_name}").sorted(), ["late", "old"])
    }

    /// no-detach-on-destroy (tmux 3.6+).
    func testTheShownSessionsEndMovesTheSameClientToTheSessionLeft() async throws {
        _ = try host.raw(["new-session", "-d", "-s", "left", "/bin/sh"])
        _ = try host.raw(["new-session", "-d", "-s", "ending", "/bin/sh"])
        attach()
        await eventually("no Panes: \(events)") { shownLayout }
        let pid = try lines("list-clients", "#{client_pid}")
        let shown = try lines("list-clients", "#{session_name}")[0]
        let other = shown == "left" ? "ending" : "left"

        _ = try host.raw(["kill-pane", "-t", "=\(shown):"])
        await eventually("the Client did not move: \(events)") { (try? lines("list-clients", "#{session_name}")) == [other] }

        XCTAssertEqual(try lines("list-clients", "#{client_pid}"), pid)
        XCTAssertFalse(events.contains { if case .ended = $0 { true } else { false } }, "\(events)")
    }

    func testAnAttachWithNoSessionEndsAndStartsNone() async throws {
        attach()
        await eventually("the source did not end") { !events.isEmpty }
        XCTAssertEqual(events, [.ended(reason: nil)])
        XCTAssertThrowsError(try host.raw(["has-session"]))
    }

    func testATmuxThatIsTooOldEndsWithTheReason() async throws {
        try "#!/bin/sh\necho 'tmux 3.1c'\n".write(to: host.shim, atomically: true, encoding: .utf8)
        attach(newSession: .init(name: "project", folder: host.home.path))
        await eventually("the source did not end") { !events.isEmpty }
        XCTAssertEqual(events, [.ended(reason: "Muxify: remote tmux 3.2 or newer is required.")])
    }

    func testAHostThatCannotBeReachedEndsWithWhatSshSaid() async throws {
        try answer("refused")
        attach()
        await eventually("the source did not end") { !events.isEmpty }
        guard case .ended(let reason?) = events.first else { return XCTFail("\(events)") }
        XCTAssertTrue(RemoteSSH.isTransportFailure(reason), reason)
    }

    func testAHostThatAsksForASignInGetsOneAndTheAttachGoesOn() async throws {
        try answer("signin")
        _ = try host.raw(["new-session", "-d", "-s", "main", "/bin/sh"])
        attach()
        await eventually("no sign-in") { !events.isEmpty }
        guard case .signIn(let invocation) = events.first else { return XCTFail("\(events)") }

        // What the owner does in a Surface.
        let signIn = Process(), input = Pipe()
        signIn.executableURL = URL(fileURLWithPath: invocation.executable)
        signIn.arguments = invocation.arguments
        signIn.standardInput = input
        try signIn.run()
        defer { host.stop(signIn) }

        await eventually("no Panes after the sign-in: \(events)") { shownLayout }
        XCTAssertTrue(events.contains(.signedIn))
    }

    func testASignInThatEndsWithNoConnectionEndsTheSource() async throws {
        try answer("signin")
        attach()
        await eventually("no sign-in") { !events.isEmpty }

        source?.signInEnded()
        await eventually("the source did not end") { events.count == 2 }
        XCTAssertEqual(events.last, .ended(reason: "user@host: Permission denied (publickey)."))
    }

    private func answer(_ mode: String) throws {
        try mode.write(to: host.root.url.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    }

    private func attach(window: WindowID? = nil, newSession: RemoteSSH.NewSession? = nil) {
        let source = connection.paneSource(newSession: newSession, picksLatestSession: true, scheduler: SystemScheduler.shared)
        source.onEvent = { [unowned self] in events.append($0) }
        source.show(window, columns: 80, rows: 24)
        self.source = source
    }

    private var shownLayout: Bool { events.contains { if case .layout = $0 { true } else { false } } }

    private var windowsSaid: [String] {
        events.compactMap { if case .windowChanged(let window) = $0 { window.rawValue } else { nil } }
    }

    private func lines(_ command: String, _ format: String) throws -> [String] {
        try host.raw([command] + (command == "list-windows" || command == "list-panes" ? ["-a"] : []) + ["-F", format])
            .split(separator: "\n").map(String.init)
    }
}
