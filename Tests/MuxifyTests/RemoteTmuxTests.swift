import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// Executes the real remote shell protocol against an isolated tmux socket.
/// No network, default tmux server, user config or real HOME is touched.
final class RemoteTmuxTests: XCTestCase {
    /// The App Window's control client writes its own marker, and no Mac is left to clear it when the link broke.
    func testTheMarkerOfAControlClientGoesWithItButNotThatOfALaterOne() throws {
        _ = try requireTmux()
        let host = try TestRemoteHost()
        defer { withExtendedLifetime(host) {} }
        _ = try host.raw(["new-session", "-d", "-s", "main", "-c", host.home.path])
        let ssh = try RemoteSSH(environment: RemoteEnvironment(name: "test", host: "unused", username: "unused"),
                                temporaryDirectory: host.root.url)
        func marker() -> String { (try? host.raw(["show-option", "-sqv", ssh.markerOption]))?.trimmingCharacters(in: .newlines) ?? "" }
        let command = try XCTUnwrap(ssh.command(["-N", "-C", "attach-session", "-t", "main"]).arguments.last)
        for later in [false, true] {
            let client = Process(), input = Pipe()
            client.executableURL = URL(fileURLWithPath: "/bin/sh")
            client.arguments = ["-c", command]
            client.environment = host.environment
            client.standardInput = input
            client.standardOutput = FileHandle.nullDevice
            try client.run()
            defer { host.stop(client) }
            input.fileHandleForWriting.write(Data("set-option -sF \(ssh.markerOption) '#{client_pid}\(Tmux.separator)#{client_name}'\n".utf8))
            eventually("no marker") { !marker().isEmpty }
            let other = "1\(Tmux.separator)client-1"
            if later { _ = try host.raw(["set-option", "-s", ssh.markerOption, other]) }

            try input.fileHandleForWriting.close()
            eventually("the client did not end") { !client.isRunning }

            XCTAssertEqual(client.terminationStatus, 0)
            XCTAssertEqual(marker(), later ? other : "")
        }
    }

    func testMissingMasterCannotFallBackToAnIndependentSshConnection() throws {
        let root = try TestDirectory()
        defer { withExtendedLifetime(root) {} }
        let ssh = try RemoteSSH(environment: RemoteEnvironment(name: "missing", host: "127.0.0.1", username: "unused"),
                                temporaryDirectory: root.url)
        // ProxyCommand=false exits locally before any SSH handshake/authentication.
        XCTAssertThrowsError(try CommandRunner().run(ssh.command(["list-sessions"]), timeout: 3)) {
            guard case .failed(let status, _) = $0 as? TmuxError else { return XCTFail("Expected fail-closed SSH, got \($0)") }
            XCTAssertEqual(status, 255)
        }
    }

    func testTheReadAfterTheClientEndsClearsTheMarkerAndReportsWhatIsLeft() throws {
        _ = try requireTmux()
        let host = try TestRemoteHost()
        defer { withExtendedLifetime(host) {} }
        let ssh = try RemoteSSH(environment: RemoteEnvironment(name: "test", host: "unused", username: "unused"),
                                temporaryDirectory: host.root.url)
        func read() throws -> TmuxSnapshot? {
            let command = try XCTUnwrap(ssh.closingInvocation().arguments.last)
            return ssh.snapshot(reported: try host.run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", command])))
        }

        let none = try XCTUnwrap(try read())
        XCTAssertFalse(none.serverRunning)
        XCTAssertEqual(none.homeDirectory, host.home.path)

        _ = try host.raw(["new-session", "-d", "-s", "project", "-n", "✳ agent", "-c", host.home.path])
        _ = try host.raw(["set-option", "-s", ssh.markerOption, "1"])
        let survivors = try XCTUnwrap(try read())
        XCTAssertEqual(survivors.windows.map(\.sessionName), ["project"])
        XCTAssertEqual(survivors.windows.map(\.name), ["✳ agent"])
        XCTAssertTrue(survivors.windows.allSatisfy(\.isRemote))
        XCTAssertEqual(try host.raw(["show-option", "-sqv", ssh.markerOption]).trimmingCharacters(in: .newlines), "")
    }

    func testAServerRestartRefusesACommandOfTheEarlierServer() throws {
        _ = try requireTmux()
        let host = try TestRemoteHost()
        defer { withExtendedLifetime(host) {} }
        let ssh = try RemoteSSH(environment: RemoteEnvironment(name: "test", host: "unused", username: "unused"),
                                temporaryDirectory: host.root.url)
        func remote(_ args: [String]) throws -> String {
            try host.run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", try XCTUnwrap(ssh.command(args).arguments.last)]))
        }
        _ = try host.raw(["new-session", "-d", "-s", "main"])
        _ = try host.raw(["set-option", "-s", ssh.markerOption, "1"])
        let name = "quotes ' ; $(echo wrong) 😃"
        let window = try remote(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", "main:", "-n", name])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(try remote(["display-message", "-p", "-t", window, "#{window_name}"])
            .trimmingCharacters(in: .newlines), name)

        _ = try host.raw(["kill-server"])
        _ = try host.raw(["new-session", "-d", "-s", "replacement"])
        XCTAssertThrowsError(try remote(["rename-window", "-t", "@0", "wrong-server"]))
        XCTAssertNotEqual(try host.raw(["display-message", "-p", "-t", "@0", "#{window_name}"])
            .trimmingCharacters(in: .whitespacesAndNewlines), "wrong-server")
    }
}
