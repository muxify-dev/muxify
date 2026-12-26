import XCTest
@testable import MuxifyCore

final class RemoteSSHTests: XCTestCase {
    private func remote(in directory: TestDirectory) throws -> RemoteSSH {
        try RemoteSSH(environment: RemoteEnvironment(name: "Home", host: "home.example.ts.net", username: "user",
                                                    port: 2222, identityFile: "/keys/space and 'quote'"),
                      temporaryDirectory: directory.url)
    }

    func testSshOptionsReadConfigRemainKeyOnlyAndMasterOnly() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        let invocation = ssh.command(["rename-window", "-t", "@0", "quotes ' ; $() 😃"])
        let args = invocation.arguments
        XCTAssertEqual(invocation.executable, "/usr/bin/ssh")
        XCTAssertEqual(Array(args.prefix(3)), ["-l", "user", "-A"])
        XCTAssertFalse(args.contains("-F"))
        XCTAssertEqual(args[try XCTUnwrap(args.firstIndex(of: "-p")) + 1], "2222")
        for option in ["BatchMode=yes", "ProxyCommand=/usr/bin/false", "PasswordAuthentication=no",
                       "KbdInteractiveAuthentication=no", "PreferredAuthentications=publickey",
                       "ClearAllForwardings=yes", "StrictHostKeyChecking=ask"] {
            XCTAssertTrue(args.contains(option), option)
        }
        XCTAssertTrue(args.contains("/keys/space and 'quote'"))
        XCTAssertTrue(args.contains("-T"))
        XCTAssertEqual(args[args.count - 2], "home.example.ts.net")
        XCTAssertTrue(args.last!.contains(Tmux.shellQuote(Tmux.shellQuote("quotes ' ; $() 😃")).dropFirst().dropLast()))
    }

    func testAgentForwardingCanBeDisabledOnEverySshLane() throws {
        let directory = try TestDirectory()
        let ssh = try RemoteSSH(environment: RemoteEnvironment(name: "Home", host: "home", username: "user", forwardAgent: false),
                                temporaryDirectory: directory.url)
        for invocation in [ssh.masterInvocation(), ssh.command(["list-sessions"]), ssh.control("check")] {
            XCTAssertTrue(invocation.arguments.contains("-a"))
            XCTAssertFalse(invocation.arguments.contains("-A"))
            XCTAssertFalse(invocation.arguments.contains("-p"))
            XCTAssertTrue(invocation.arguments.contains("ForkAfterAuthentication=no"))
        }
    }

    func testSshConfigSuppliesAliasPortAndIdentityAgentWhileMuxifyOwnsConnection() throws {
        let directory = try TestDirectory()
        let config = directory.url.appendingPathComponent("config")
        let agent = directory.url.appendingPathComponent("agent.sock").path
        try """
        Host fixture
            HostName fixture.example
            User ssh-config-user
            Port 2201
            IdentityAgent \(agent)
            ForwardAgent no
            ProxyJump jump.example
            ControlMaster auto
            ControlPersist yes
            ControlPath /tmp/shared-ssh-socket
            ForkAfterAuthentication yes
            RemoteCommand echo unwanted-shell
        """.write(to: config, atomically: true, encoding: .utf8)
        func resolved(_ environment: RemoteEnvironment) throws -> [String: String] {
            let ssh = try RemoteSSH(environment: environment, temporaryDirectory: directory.url)
            // A fixture config instead of modifying the user's ~/.ssh/config.
            let owner = ssh.masterInvocation()
            let output = try CommandRunner().run(CommandInvocation(
                executable: owner.executable, arguments: ["-G", "-F", config.path] + owner.arguments
            ))
            let values = Dictionary(output.split(separator: "\n").compactMap { line -> (String, String)? in
                let fields = line.split(separator: " ", maxSplits: 1)
                guard fields.count == 2 else { return nil }
                return (String(fields[0]), String(fields[1]))
            }, uniquingKeysWith: { first, _ in first })
            XCTAssertEqual(values["hostname"], "fixture.example")
            XCTAssertEqual(values["user"], environment.username)
            XCTAssertEqual(values["identityagent"], agent)
            XCTAssertEqual(values["proxyjump"], "jump.example")
            XCTAssertEqual(values["controlpath"], ssh.socketPath)
            XCTAssertEqual(values["controlpersist"], "no")
            XCTAssertEqual(values["forkafterauthentication"], "no")
            XCTAssertNil(values["remotecommand"])
            return values
        }
        let defaults = try resolved(RemoteEnvironment(name: "fixture", host: "fixture", username: "user"))
        XCTAssertEqual(defaults["port"], "2201")
        XCTAssertEqual(defaults["forwardagent"], "yes")
        let overridden = try resolved(RemoteEnvironment(name: "fixture", host: "fixture", username: "user", port: 2222, forwardAgent: false))
        XCTAssertEqual(overridden["port"], "2222")
        XCTAssertEqual(overridden["forwardagent"], "no")
    }

    func testEachConnectionHasAPrivateSocketAndMarker() throws {
        let directory = try TestDirectory()
        let first = try remote(in: directory)
        let second = try remote(in: directory)
        XCTAssertNotEqual(first.socketPath, second.socketPath)
        XCTAssertNotEqual(first.markerOption, second.markerOption)
        XCTAssertLessThan(first.socketPath.utf8.count, 104)
        let permissions = try FileManager.default.attributesOfItem(atPath: first.directory.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700)
    }

    func testTheSignInAsksInItsTerminalAndItsScriptsParse() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        let invocation = ssh.signInInvocation()
        XCTAssertEqual(invocation.executable, "/bin/sh")
        let script = try XCTUnwrap(invocation.arguments.last)
        XCTAssertTrue(script.contains("SSH_ASKPASS_REQUIRE=never"))
        XCTAssertTrue(script.contains("ControlMaster=auto"))
        XCTAssertTrue(script.contains("ControlPersist=no"))
        XCTAssertFalse(script.contains("BatchMode=yes"), "a sign-in that asks nothing is no sign-in")
        XCTAssertNoThrow(try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-n", "-c", script])))
        let preparation = try XCTUnwrap(ssh.preparation(window: nil, picksLatestSession: true,
                                                        newSession: .init(name: "quo'te", folder: "/a b")).arguments.last)
        XCTAssertNoThrow(try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-n", "-c", preparation])))
    }

    func testOnlyARefusedSignInAsksTheUser() {
        XCTAssertTrue(RemoteSSH.needsSignIn("user@host: Permission denied (publickey)."))
        XCTAssertTrue(RemoteSSH.needsSignIn("Host key verification failed."))
        XCTAssertFalse(RemoteSSH.needsSignIn("ssh: connect to host home port 22: Connection refused"))
    }

    func testMutationChecksOwnMarkerAndClientPid() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        let command = ssh.command(["switch-client", "-c", "/dev/pts/12", "-t", "$0:@0"]).arguments.last!
        XCTAssertTrue(command.contains("#{client_pid}"))
        XCTAssertTrue(command.contains(ssh.markerOption))
        XCTAssertTrue(command.contains("remote tmux client changed"))
        XCTAssertFalse(ssh.command(["show-option", "-sqv", ssh.markerOption]).arguments.last!.contains("attachment is no longer available"))
    }

    func testReconnectDistinguishesTransportFromAuthenticationOrSetupFailure() {
        for (error, expected) in [
            ("Connection reset by peer", true),
            ("Permission denied (publickey).", false),
            ("Host key verification failed.", false),
            ("", false),
            ("The authenticity of host home cannot be established.", false),
            ("Timeout, server home not responding.", true),
            ("Muxify: tmux was not found on the remote machine.", false),
            ("Muxify: remote tmux 3.2 or newer is required.", false),
        ] {
            XCTAssertEqual(RemoteSSH.isTransportFailure(error), expected, error)
        }
    }

    func testAnIncompleteSnapshotCannotBeMistakenForNoSessions() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        let start = "Muxify snapshot \(ssh.nonce)\n" + "/home/test\(Tmux.separator)host\nempty\n"
        XCTAssertNil(ssh.snapshot(reported: start))
        let whole = try XCTUnwrap(ssh.snapshot(reported: "a line of the shell\n" + start + "Muxify snapshot end \(ssh.nonce)\n"))
        XCTAssertFalse(whole.serverRunning)
        XCTAssertEqual(whole.homeDirectory, "/home/test")
    }

    func testOnlyTheListenerWatchesTheMarkerAndTheAttachKillsNoListener() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        XCTAssertTrue(ssh.command(["-C", "attach-session", "-f", "no-output,ignore-size"]).arguments.last!.contains("kill -HUP"))
        XCTAssertFalse(ssh.command(["list-sessions"]).arguments.last!.contains("kill -HUP"))
        let script = try XCTUnwrap(ssh.preparation(window: nil, picksLatestSession: true, newSession: nil).arguments.last)
        let kills = script.components(separatedBy: "\n").filter { $0.contains("kill") }
        XCTAssertEqual(kills.count, 1, "no listener is ended, each channel ends itself; only an earlier Muxify's Watch Session is")
        XCTAssertTrue(kills.first?.contains(EnvironmentPublisher.leftoverWatchSession) == true)
    }

    func testTheHostServerIsAChannelOfTheMasterThatNeverSignsInOnItsOwn() throws {
        let directory = try TestDirectory()
        let ssh = try remote(in: directory)
        let arguments = ssh.serverInvocation().arguments
        for option in ["ControlMaster=no", "BatchMode=yes", "ProxyCommand=/usr/bin/false"] {
            XCTAssertTrue(arguments.contains(option), option)
        }
        XCTAssertTrue(arguments.contains("-T"))
        XCTAssertTrue(arguments.last!.contains("exec \"$muxify\" server"))
    }
}
