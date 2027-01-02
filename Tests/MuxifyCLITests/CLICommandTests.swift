import XCTest
@testable import MuxifyCLI
import MuxifyCore

final class CLICommandTests: XCTestCase {
    func testHelpDoesNotNeedTmux() throws {
        let cases: [([String], [String])] = [
            (["--help"], []), (["-h"], []), (["help"], []), (["browser", "--help"], ["browser"]),
            (["browser", "open", "--help"], ["browser", "open"]), (["session", "-h"], ["session"]),
            (["session", "open", "--help"], ["session", "open"]), (["extensions", "--help"], ["extensions"]),
            (["extensions", "install", "--help"], ["extensions", "install"]), (["browser", "unknown", "--help"], ["browser"]),
        ]
        for (arguments, scope) in cases {
            XCTAssertEqual(try CLICommand(arguments: arguments, environment: [:]), .help(scope: scope), "\(arguments)")
        }
    }

    func testVersionIsTheOnlyArgument() throws {
        XCTAssertEqual(try CLICommand(arguments: ["--version"], environment: [:]), .version)
    }

    func testIncompleteAndUnknownCommandsReturnTheUsageOfWhatTheyName() {
        let cases: [([String], [String])] = [
            ([], []), (["unknown"], []), (["browser"], ["browser"]), (["browser", "unknown"], ["browser"]),
            (["browser", "open"], ["browser", "open"]), (["browser", "open", "--window"], ["browser", "open"]),
            (["session"], ["session"]), (["session", "close"], ["session"]), (["session", "open"], ["session", "open"]),
            (["extensions"], ["extensions"]), (["extensions", "unknown"], ["extensions"]),
        ]
        for (arguments, scope) in cases {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: [:]), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual((error as? CLIError)?.isUsage, true, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, CLIVerbs.usage(for: scope), "\(arguments)")
            }
        }
    }

    func testBrowserAvailableAndTheSkillSayWhatRemoteMeansForBrowserCommands() throws {
        let help = CLIVerbs.usage(for: ["browser", "available"])
        XCTAssertTrue(help.contains("Browser commands work, but the Mac's\n"), help)
        XCTAssertTrue(help.contains("Browser cannot load this Host's localhost."), help)
        let skill = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../extensions/skills/muxify/SKILL.md")
        let text = try String(contentsOf: skill, encoding: .utf8)
        XCTAssertTrue(text.contains("Browser commands work, but the Mac's Browser cannot load this Host's `localhost`"), text)
    }

    func testHelpShowsOnlyTheVerbsThatTheWordsName() {
        let browser = CLIVerbs.usage(for: ["browser"])
        XCTAssertTrue(browser.hasPrefix("usage: muxify browser open"), browser)
        XCTAssertTrue(browser.contains("muxify browser available"), browser)
        XCTAssertFalse(browser.contains("muxify topic"), browser)
        XCTAssertFalse(browser.contains("Optional tmux binding"), browser)

        let open = CLIVerbs.usage(for: ["browser", "open"])
        XCTAssertEqual(open.components(separatedBy: "muxify ").count - 1, 1, open)

        let move = CLIVerbs.usage(for: ["window", "move"])
        XCTAssertTrue(move.contains("--topic <id|label>  an open Topic"), move)
        XCTAssertTrue(move.contains("Optional tmux binding"), move)
        XCTAssertFalse(move.contains("muxify window zoom"), move)

        let all = CLIVerbs.usage
        for verb in CLIVerbs.all { XCTAssertTrue(all.contains("muxify " + verb.path.rawValue), verb.path.rawValue) }
    }

    func testBrowserTargetsCallingPaneAndKeepsURLsSeparate() throws {
        XCTAssertEqual(try CLICommand(arguments: ["browser", "open", "localhost:3000", "https://example.com/#token=secret"],
                                      environment: ["TMUX_PANE": "%7"]),
                       .browserOpen(window: "%7", tab: nil, urls: ["localhost:3000", "https://example.com/#token=secret"], json: false))
    }

    func testBrowserExplicitWindowWorksOutsideTmux() throws {
        for options in [["--window", "@12"], ["-w", "@12"], ["--window=@12"]] {
            XCTAssertEqual(try CLICommand(arguments: ["browser", "open"] + options + ["https://example.com"], environment: [:]),
                           .browserOpen(window: "@12", tab: nil, urls: ["https://example.com"], json: false))
        }
        XCTAssertEqual(try CLICommand(arguments: ["browser", "open", "--window", "@12", "--", "-url"], environment: [:]),
                       .browserOpen(window: "@12", tab: nil, urls: ["-url"], json: false))
    }

    func testBrowserRejectsMissingTargetUnknownOptionsAndWhitespace() {
        XCTAssertThrowsError(try CLICommand(arguments: ["browser", "open", "localhost:3000"], environment: [:]))
        for argument in ["--unknown", "https://example.com/a b", "https://example.com/a\nb"] {
            XCTAssertThrowsError(try CLICommand(arguments: ["browser", "open", argument], environment: ["TMUX_PANE": "%7"]))
        }
    }

    func testSessionNamesMayBeQuotedUnquotedOrStartWithAnOption() throws {
        for arguments in [["my sessionPath"], ["my", "sessionPath"]] {
            XCTAssertEqual(try CLICommand(arguments: ["session", "open"] + arguments), .sessionOpen(name: "my sessionPath"))
        }
        XCTAssertEqual(try CLICommand(arguments: ["session", "open", "--", "--help"]), .sessionOpen(name: "--help"))
    }

    func testExtensionsInstallNeedsNoTmuxAndRejectsArguments() throws {
        XCTAssertEqual(try CLICommand(arguments: ["extensions", "install"], environment: [:]), .extensionsInstall)
        XCTAssertThrowsError(try CLICommand(arguments: ["extensions", "install", "unexpected"], environment: [:])) { error in
            XCTAssertEqual(error.localizedDescription, "extensions install takes no arguments")
        }
    }

    func testExtensionsCheckNeedsNoTmuxAndRejectsArguments() throws {
        XCTAssertEqual(try CLICommand(arguments: ["extensions", "check"], environment: [:]), .extensionsCheck)
        XCTAssertThrowsError(try CLICommand(arguments: ["extensions", "check", "unexpected"], environment: [:])) { error in
            XCTAssertEqual(error.localizedDescription, "extensions check takes no arguments")
        }
    }

    func testExtensionsCheckRunsTheBundledInstallerDryAndExitsWithItsStatus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-cli-extensions-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Muxify.app/Contents/Resources")
        let executable = resources.appendingPathComponent("bin/muxify")
        let installer = resources.appendingPathComponent("extensions/install.sh")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try Data().write(to: installer)
        let runner = RecordingRunner(results: [.init(status: 3, output: "pi: outdated (extension)\n")])
        let status = try await CLICommand.extensionsCheck.execute(using: runner, executableURL: executable)
        XCTAssertEqual(status, 3)
        XCTAssertEqual(runner.calls, [.init(command: "/bin/sh", arguments: [installer.path, "--check"], quiet: false)])
    }

    func testExtensionsInstallerIsLocatedThroughRelativeSymlink() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-cli-extensions-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Muxify.app/Contents/Resources")
        let executable = resources.appendingPathComponent("bin/muxify")
        let installer = resources.appendingPathComponent("extensions/install.sh")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try Data().write(to: installer)
        let link = root.appendingPathComponent("installed-muxify")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "Muxify.app/Contents/Resources/bin/muxify")
        let runner = RecordingRunner(results: [.init(status: 0, output: "")])
        try await CLICommand.extensionsInstall.execute(using: runner, executableURL: link)
        XCTAssertEqual(runner.calls, [.init(command: "/bin/sh", arguments: [installer.path], quiet: false)])
    }

    func testMissingExtensionsInstallerDoesNotRunACommand() async {
        let runner = RecordingRunner(results: [])
        do {
            try await CLICommand.extensionsInstall.execute(using: runner, executableURL: URL(fileURLWithPath: "/missing/bin/muxify"))
            XCTFail("Expected missing installer error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Extension installer is missing beside the command line tool")
        }
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testMissingBrowserWindowDoesNotWriteOptions() async {
        for result in [CLICommandResult(status: 1, output: ""), .init(status: 0, output: "")] {
            let runner = RecordingRunner(results: [result])
            do {
                try await CLICommand.browserOpen(window: "@404", tab: nil, urls: ["localhost:3000"], json: false).execute(using: runner)
                XCTFail("Expected missing Window error")
            } catch {
                XCTAssertEqual(error.localizedDescription, "no tmux Window or Pane '@404'")
            }
            XCTAssertEqual(runner.calls.count, 1)
        }
    }

    func testSessionUsesExactNameAndPercentEncodesUTF8() async throws {
        let runner = RecordingRunner(results: [.init(status: 0, output: ""), .init(status: 0, output: ""), .init(status: 0, output: "")])
        #if os(macOS)
        try await CLICommand.sessionOpen(name: "a &猫").execute(using: runner)
        #else
        // A Linux Host with no Host Server's socket has no Muxify to reach, and no `open` to run.
        do {
            try await CLICommand.sessionOpen(name: "a &猫").execute(using: runner)
            XCTFail("a Host with no Host Server must fail the view verb")
        } catch let error as CLIError {
            XCTAssertTrue(error.message.hasPrefix("cannot reach Muxify"), error.message)
        }
        XCTAssertEqual(runner.calls.count, 2)
        #endif
        guard runner.calls.count == 3 else { return }
        XCTAssertEqual(runner.calls, [
            .init(command: "tmux", arguments: ["has-session", "-t", "=a &猫"], quiet: true),
            // No Host Server's socket in @muxify_browser_socket: this is the Mac, whose app `open` reaches.
            .init(command: "tmux", arguments: ["show-options", "-sqv", "@muxify_browser_socket"], quiet: true),
            .init(command: "open", arguments: ["muxify://select?session=%61%20%26%e7%8c%ab"], quiet: false),
        ])
    }

    func testWindowOpenNamesTheWindowOfTheTargetOrOfTheCallerPane() throws {
        XCTAssertEqual(try CLICommand(arguments: ["window", "open"], environment: ["TMUX_PANE": "%7"]), .windowOpen(target: "%7"))
        XCTAssertEqual(try CLICommand(arguments: ["window", "open", "--window", "@12"], environment: ["TMUX_PANE": "%7"]), .windowOpen(target: "@12"))
        XCTAssertEqual(try CLICommand(arguments: ["window", "open", "--pane", "%3"], environment: [:]), .windowOpen(target: "%3"))
        for arguments in [["window", "open"], ["window", "open", "--topic", "Fix"], ["window", "open", "@12"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: [:]), "\(arguments)")
        }
    }

    func testWindowOpenOpensTheURLOfTheWindowThatTmuxNames() async throws {
        let runner = RecordingRunner(results: [.init(status: 0, output: "@12\n"), .init(status: 0, output: "/tmp/tmux-1/default.muxify-browser\n"),
                                               .init(status: 0, output: "")])
        #if os(macOS)
        try await CLICommand.windowOpen(target: "%7").execute(using: runner)
        #else
        do {
            try await CLICommand.windowOpen(target: "%7").execute(using: runner)
            XCTFail("a Host with no Host Server must fail the view verb")
        } catch {}
        #endif
        guard runner.calls.count == 3 else { return }
        XCTAssertEqual(runner.calls, [
            .init(command: "tmux", arguments: ["list-panes", "-t", "%7", "-F", "#{window_id}"], quiet: true),
            // The Mac app's own socket takes no `select`: macOS `open` reaches the app.
            .init(command: "tmux", arguments: ["show-options", "-sqv", "@muxify_browser_socket"], quiet: true),
            .init(command: "open", arguments: ["muxify://select?window=%40%31%32"], quiet: false),
        ])
    }

    func testWindowOpenOfAMissingWindowDoesNotOpenTheApp() async {
        let runner = RecordingRunner(results: [.init(status: 1, output: "")])
        do {
            try await CLICommand.windowOpen(target: "@404").execute(using: runner)
            XCTFail("Expected missing Window error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "no tmux Window or Pane '@404'")
        }
        XCTAssertEqual(runner.calls.count, 1)
    }

    func testMissingSessionDoesNotOpenApp() async {
        let runner = RecordingRunner(results: [.init(status: 1, output: "")])
        do {
            try await CLICommand.sessionOpen(name: "missing").execute(using: runner)
            XCTFail("Expected missing Session error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "no tmux session 'missing'")
        }
        XCTAssertEqual(runner.calls.count, 1)
    }

    func testSubcommandFailurePreservesExitCode() async {
        let runner = RecordingRunner(results: [.init(status: 0, output: "@12\n"), .init(status: 0, output: ""),
                                               .init(status: 0, output: "@12\n"), .init(status: 7, output: "")])
        do {
            try await CLICommand.browserOpen(window: "%7", tab: nil, urls: ["localhost:3000"], json: false).execute(using: runner)
            XCTFail("Expected tmux failure")
        } catch {
            XCTAssertEqual((error as? CLIError)?.exitCode, 7)
        }
    }

    func testMarkReadVerbsSendTheirScopeWithTheTargetOrTheCallingPane() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func read(_ command: RequestInvocation.Command, target: EnvironmentTarget? = nil, caller: PaneID? = caller) -> CLICommand {
            .request(RequestInvocation(command: command, target: target, caller: caller, output: .text, paths: paths))
        }
        let cases: [([String], CLICommand)] = [
            (["topic", "mark-read"], read(.markRead(.read, scope: .topic))),
            (["topic", "mark-unread", "--topic", "Fix"], read(.markRead(.unread, scope: .topic), target: .topic(.named("Fix")))),
            (["topic", "mark-read", "--topic-only", "--topic", "Fix"], read(.markRead(.read, scope: .topicMark), target: .topic(.named("Fix")))),
            (["topic", "mark-unread", "--topic-only"], read(.markRead(.unread, scope: .topicMark))),
            (["session", "mark-read", "--session", "gs/fix"], read(.markRead(.read, scope: .session), target: .sessionName("gs/fix"))),
            (["window", "mark-unread", "--window", "@12"], read(.markRead(.unread, scope: .window), target: .window(WindowID(rawValue: "@12")!))),
            (["agent", "mark-read", "--pane", "%3"], read(.markRead(.read, scope: .pane), target: .pane(PaneID(rawValue: "%3")!))),
            (["mark-all-read"], read(.markAllRead)),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: arguments, environment: inside), expected, "\(arguments)")
        }
        for arguments in [["agent", "mark-read", "--window", "@12"], ["window", "mark-read", "--session", "gs"], ["mark-all-read", "--pane", "%3"],
                          ["topic", "mark-read", "now"], ["session", "mark-read", "--topic-only"], ["mark-all-read", "--topic-only"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testEnvironmentShowTakesOnlyJSONAndNoTarget() throws {
        let environment = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: environment, home: "/home/me")
        func show(_ output: RequestInvocation.Output) -> CLICommand {
            .request(RequestInvocation(command: .environmentShow, target: nil, caller: nil, output: output, paths: paths))
        }
        XCTAssertEqual(try CLICommand(arguments: ["environment", "show"], environment: environment), show(.text))
        XCTAssertEqual(try CLICommand(arguments: ["environment", "show", "--json"], environment: environment), show(.json))
        XCTAssertEqual(try CLICommand(arguments: ["environment", "--help"], environment: environment), .help(scope: ["environment"]))
        for arguments in [["environment", "show", "extra"], ["environment", "show", "--topic", "Fix"], ["environment", "show", "--pane", "%3"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
        XCTAssertTrue(CLIVerbs.usage(for: ["environment", "show"]).contains("use topic show"), "the help names topic show for Windows and Panes")
    }

    func testTopicCommandsTakeTheCallingPaneAndAtMostOneExplicitTarget() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let outside = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        let window = EnvironmentTarget.window(try XCTUnwrap(WindowID(rawValue: "@12")))
        let pane = EnvironmentTarget.pane(try XCTUnwrap(PaneID(rawValue: "%3")))
        func topic(_ command: RequestInvocation.Command, target: EnvironmentTarget? = nil, caller: PaneID? = caller,
                   output: RequestInvocation.Output = .text) -> CLICommand {
            .request(RequestInvocation(command: command, target: target, caller: caller, output: output, paths: paths))
        }
        let cases: [([String], [String: String], CLICommand)] = [
            (["new", "Fix reward"], outside, topic(.new(title: "Fix reward"), caller: nil)),
            (["new", "Fix reward", "--json"], inside, topic(.new(title: "Fix reward"), output: .json)),
            (["add-session", "tools"], inside, topic(.addSession(directory: "tools", newWorktree: nil))),
            (["add-session", "tools", "--topic", "Fix reward"], outside,
             topic(.addSession(directory: "tools", newWorktree: nil), target: .topic(.named("Fix reward")), caller: nil)),
            (["add-session", "tools", "--worktree"], inside, topic(.addSession(directory: "tools", newWorktree: .head))),
            (["add-session", "--base", "origin/main", "tools", "--worktree"], inside,
             topic(.addSession(directory: "tools", newWorktree: .ref("origin/main")))),
            (["add-session", "tools", "--worktree", "--branch", "fix"], inside, topic(.addSession(directory: "tools", newWorktree: .branch("fix")))),
            (["add-session", "tools", "--name", "agent", "--worktree", "--", "claude", "Read x.md", "--worktree"], inside,
             topic(.addSession(directory: "tools", newWorktree: .head, name: "agent", command: ["claude", "Read x.md", "--worktree"]))),
            (["settle", "--window", "@12"], inside, topic(.settle(removeWorktrees: false), target: window)),
            (["settle", "--json", "--pane", "%3"], inside, topic(.settle(removeWorktrees: false), target: pane, output: .json)),
            (["settle", "--remove-worktrees"], inside, topic(.settle(removeWorktrees: true))),
            (["list"], outside, topic(.list, caller: nil)),
            (["list", "--json"], inside, topic(.list, output: .json)),
            (["show"], inside, topic(.show(conversations: false))),
            (["show", "--topic", "Fix reward", "--json"], outside, topic(.show(conversations: false), target: .topic(.named("Fix reward")), caller: nil, output: .json)),
            (["show", "--pane", "%3"], inside, topic(.show(conversations: false), target: pane)),
            (["show", "--conversations", "--json"], inside, topic(.show(conversations: true), output: .json)),
            (["exec", "--", "git", "status", "--short"], inside, topic(.exec(sessionPath: nil, timeout: 60, command: ["git", "status", "--short"]))),
            (["exec", "--topic", "Fix reward", "--session", "tools", "--timeout", "2.5", "--json", "--", "make", "--", "-j"], outside,
             topic(.exec(sessionPath: "tools", timeout: 2.5, command: ["make", "--", "-j"]), target: .topic(.named("Fix reward")),
                   caller: nil, output: .json)),
            (["status"], inside, topic(.status(sessionPath: nil))),
            (["status", "--session", "tools", "--topic", "Fix reward", "--json"], outside,
             topic(.status(sessionPath: "tools"), target: .topic(.named("Fix reward")), caller: nil, output: .json)),
            (["diff"], inside, topic(.diff(sessionPath: nil, stat: false))),
            (["diff", "--stat", "--window", "@12"], inside, topic(.diff(sessionPath: nil, stat: true), target: window)),
            (["exec", "--pane", "%3", "--", "pwd", "--json"], inside, topic(.exec(sessionPath: nil, timeout: 60, command: ["pwd", "--json"]), target: pane)),
        ]
        for (arguments, environment, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: ["topic"] + arguments, environment: environment), expected, "\(arguments)")
        }
        XCTAssertThrowsError(try CLICommand(arguments: ["topic", "settle"], environment: ["TMUX_PANE": "not-a-pane"]),
                             "a TMUX_PANE that is not a Pane id is no caller") { error in
            XCTAssertEqual((error as? CLIError)?.message,
                           "TMUX_PANE not-a-pane is not a tmux Pane id; name the target with --topic <id|label>, --window <id> or --pane <id>")
            XCTAssertEqual((error as? CLIError)?.exitCode, 2)
        }
        for (environment, topics) in [(["XDG_STATE_HOME": "/state"], "/state/muxify/muxify.db"),
                                      (["HOME": "/home/me"], "/home/me/.local/state/muxify/muxify.db")] {
            guard case .request(let invocation) = try CLICommand(arguments: ["topic", "list"], environment: environment) else {
                return XCTFail("\(environment): expected topic list")
            }
            XCTAssertEqual(invocation.paths.stateDatabase.path, topics)
        }
    }

    func testSessionListTakesOnlyJson() throws {
        let environment = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: environment, home: "/home/me")
        guard case .sessionList(let invocation) = try CLICommand(arguments: ["session", "list", "--json"], environment: environment) else { return XCTFail("expected Session list") }
        XCTAssertEqual(invocation.paths, paths)
        XCTAssertEqual(invocation.output, .json)
        for arguments in [["session"], ["session", "show"], ["session", "list", "extra"], ["session", "list", "--pane", "%3"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: [:]), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testWindowMoveTakesTheTopicAndTheCallersWindowOrOneExplicitTarget() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let outside = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func move(_ topic: String, target: EnvironmentTarget? = nil, caller: PaneID? = caller,
                  output: RequestInvocation.Output = .text) -> CLICommand {
            .request(RequestInvocation(command: .moveWindow(topic: topic, session: nil, newSession: false), target: target, caller: caller,
                                       output: output, paths: paths))
        }
        let cases: [([String], [String: String], CLICommand)] = [
            (["--topic", "Fix reward"], inside, move("Fix reward")),
            (["--window", "@12", "--topic", "Fix"], outside, move("Fix", target: .window(try XCTUnwrap(WindowID(rawValue: "@12"))), caller: nil)),
            (["--topic", "Fix", "--pane", "%3", "--json"], inside, move("Fix", target: .pane(try XCTUnwrap(PaneID(rawValue: "%3"))), output: .json)),
            (["--new-topic"], inside, .request(RequestInvocation(command: .moveToNewTopic(title: ""), target: nil, caller: caller, output: .text, paths: paths))),
            (["--new-topic", "Fix", "--window", "@12"], outside,
             .request(RequestInvocation(command: .moveToNewTopic(title: "Fix"), target: .window(try XCTUnwrap(WindowID(rawValue: "@12"))),
                                        caller: nil, output: .text, paths: paths))),
            (["--new-window", "logs"], inside, .request(RequestInvocation(command: .moveToNewWindow(title: "logs"), target: nil, caller: caller,
                                                                           output: .text, paths: paths))),
        ]
        for (arguments, environment, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: ["window", "move"] + arguments, environment: environment), expected, "\(arguments)")
        }
        XCTAssertEqual(try CLICommand(arguments: ["window", "move", "--help"], environment: [:]), .help(scope: ["window", "move"]))
        let oneDestination = "window move takes one destination: --topic <id|label>, --new-topic [\"title\"], --new-window [\"title\"], "
            + "--before <window> or --after <window>"
        let errors: [([String], [String: String], String)] = [
            (["window"], inside, CLIVerbs.usage(for: ["window"])), (["window", "list"], inside, CLIVerbs.usage(for: ["window"])),
            (["window", "move", "--topic"], inside, CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "Fix"], inside, oneDestination),
            (["window", "move"], inside, oneDestination),
            (["window", "move", "--topic", "Fix", "--new-topic"], inside,
             oneDestination),
            (["window", "move", "--new-topic", "a", "b"], inside, CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "--new-window", "--window", "@1"], inside,
             "window move --new-window does not take --window; name the target with --pane <id>"),
            (["window", "move", "--topic", ""], inside, "--topic takes the id or label of an open Topic"),
            (["window", "move", "--topic", "Fix", "--window", "@1", "--pane", "%2"], inside, "give only one of --window and --pane"),
            (["window", "move", "--topic", "Fix", "--window", "%1"], inside, "--window takes a tmux Window id, e.g. @12"),
            (["window", "move", "--topic", "Fix"], [:], "not inside tmux; name the target with --window <id> or --pane <id>"),
        ]
        for (arguments, environment, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testUnbenchAndBenchTakeTheNamedSessionOrTheCallersCardAndMakeAGuestIsTheAliasOfUnbench() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let outside = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        XCTAssertEqual(try CLICommand(arguments: ["topic", "unbench"], environment: inside),
                       .request(RequestInvocation(command: .unbench, target: nil, caller: caller, output: .text, paths: paths)))
        XCTAssertEqual(try CLICommand(arguments: ["topic", "make-guest"], environment: inside),
                       .request(RequestInvocation(command: .makeGuest, target: nil, caller: caller, output: .text, paths: paths)))
        XCTAssertEqual(RequestInvocation.Command.makeGuest.phrase, "topic make-guest")
        XCTAssertEqual(RequestInvocation.Command.unbench.phrase, "topic unbench")
        XCTAssertEqual(try CLICommand(arguments: ["topic", "bench", "--session", "my notes", "--json"], environment: outside),
                       .request(RequestInvocation(command: .benchTopic, target: .sessionName("my notes"), caller: nil, output: .json, paths: paths)))
        let errors: [([String], [String: String], String)] = [
            (["topic", "unbench", "notes"], inside, CLIVerbs.usage(for: ["topic", "unbench"])),
            (["topic", "unbench", "--session"], inside, CLIVerbs.usage(for: ["topic", "unbench"])),
            (["topic", "make-guest", "notes"], inside, CLIVerbs.usage(for: ["topic", "make-guest"])),
        ]
        for (arguments, environment, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testAgentListTakesTheFiltersAndJson() throws {
        let environment = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: environment, home: "/home/me")
        func agent(topic: String? = nil, status: AgentStatus? = nil, unreadOnly: Bool = false,
                   output: RequestInvocation.Output = .text) -> CLICommand {
            .agent(AgentInvocation(topic: topic, status: status, unreadOnly: unreadOnly, output: output, paths: paths))
        }
        let cases: [([String], CLICommand)] = [
            (["list"], agent()),
            (["list", "--json"], agent(output: .json)),
            (["list", "--topic", "Fix reward", "--status", "blocked", "--unread"],
             agent(topic: "Fix reward", status: .blocked, unreadOnly: true)),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: ["agent"] + arguments, environment: environment), expected, "\(arguments)")
        }
        XCTAssertEqual(try CLICommand(arguments: ["agent", "list", "--help"], environment: [:]), .help(scope: ["agent", "list"]))
        let errors: [([String], String)] = [
            (["agent"], CLIVerbs.usage(for: ["agent"])), (["agent", "show"], CLIVerbs.usage(for: ["agent"])), (["agent", "list", "extra"], CLIVerbs.usage(for: ["agent", "list"])),
            (["agent", "list", "--topic"], CLIVerbs.usage(for: ["agent", "list"])), (["agent", "list", "--pane", "%3"], CLIVerbs.usage(for: ["agent", "list"])),
            (["agent", "list", "--status", "idle"], "--status takes working, blocked, done or failed"),
            (["agent", "list", "--topic", ""], "--topic takes the id or label of an open Topic"),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testAgentConversationTakesOneSourceTheSelectionAndTheOutput() throws {
        let environment = ["HOME": "/home/me", "CODEX_HOME": "/codex"]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let roots = TranscriptRoots(environment: environment, home: URL(fileURLWithPath: "/home/me"))
        let pane = try XCTUnwrap(PaneID(rawValue: "%12"))
        func read(_ source: AgentConversationInvocation.Source, _ selection: EntrySelection = EntrySelection(window: .tail(20)),
                  info: Bool = false, output: RequestInvocation.Output = .text) -> AgentConversationInvocation {
            AgentConversationInvocation(source: source, selection: selection, info: info, output: output, roots: roots)
        }
        let all = Set(Entry.Role.allCases)
        let cases: [([String], AgentConversationInvocation)] = [
            (["%12"], read(.pane(pane))),
            (["--conversation", "abc-1", "--kind", "codex", "--json"], read(.conversation(AgentConversation(kind: .codex, id: "abc-1")), output: .json)),
            (["--transcript", "t.jsonl"], read(.transcript(path: "t.jsonl", kind: nil))),
            (["--transcript", "t.jsonl", "--kind", "pi", "--info"], read(.transcript(path: "t.jsonl", kind: .pi), info: true)),
            (["%12", "--tools", "--range", "-20..-1", "--full"], read(.pane(pane), EntrySelection(roles: all, window: .range(-20, -1), maxChars: nil))),
            (["%12", "--range", "40.."], read(.pane(pane), EntrySelection(window: .range(40, nil)))),
            (["%12", "--after", "61", "--max-chars", "500"], read(.pane(pane), EntrySelection(after: 61, maxChars: 500))),
            (["%12", "--grep", "auth", "--context", "2", "--head", "3"],
             read(.pane(pane), EntrySelection(grep: try .init(pattern: "auth", context: 2), window: .head(3)))),
            (["%12", "--tool", "Bash,Edit"], read(.pane(pane), EntrySelection(roles: [.toolCall, .toolResult], tools: ["Bash", "Edit"]))),
            (["%12", "--role", "user,tool_result"], read(.pane(pane), EntrySelection(roles: [.user, .toolResult]))),
            (["%12", "--since", "2h"], read(.pane(pane), EntrySelection(since: now.addingTimeInterval(-7200)))),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: ["agent", "conversation"] + arguments, environment: environment, now: now),
                           .agentConversation(expected), "\(arguments)")
        }
        XCTAssertEqual(try CLICommand(arguments: ["agent", "conversation", "%12"], environment: environment),
                       .agentConversation(read(.pane(pane))))
        XCTAssertEqual(try CLICommand(arguments: ["agent", "conversation", "--help"], environment: [:]), .help(scope: ["agent", "conversation"]))
        let errors: [([String], String)] = [
            ([], "name the conversation with a Pane, --conversation <id> --kind <kind> or --transcript <path>"),
            (["%1", "--transcript", "t.jsonl"], "name the conversation with a Pane, --conversation <id> --kind <kind> or --transcript <path>"),
            (["@1"], "agent conversation takes a tmux Pane id, e.g. %3"),
            (["--conversation", "abc"], "--conversation needs --kind claude, codex, pi or opencode"),
            (["--conversation", "../abc", "--kind", "claude"], "--conversation takes an id of letters, digits, _ and -"),
            (["%1", "--kind", "claude"], "--kind goes with --conversation or --transcript, not with a Pane"),
            (["--transcript", "t.json", "--kind", "opencode"], "OpenCode keeps no Transcript file; read it with --conversation <id> --kind opencode"),
            (["%1", "--kind", "gpt"], "--kind takes claude, codex, pi or opencode"),
            (["%1", "--head", "2", "--tail", "2"], "give only one of --head, --tail and --range"),
            (["%1", "--tail", "0"], "--tail takes a whole number above 0"),
            (["%1", "--range", "..", "--json"], "--range takes A..B, e.g. 40..60, -20..-1 or 40.."),
            (["%1", "--range", "4-6"], "--range takes A..B, e.g. 40..60, -20..-1 or 40.."),
            (["%1", "--tools", "--role", "user"], "give only one of --role, --tools and --tool"),
            (["%1", "--role", "system"], "--role takes user, assistant, tool_call, tool_result or all, separated by commas"),
            (["%1", "--context", "2"], "--context goes with --grep"),
            (["%1", "--grep", "("], "--grep takes a regular expression; ( is not one"),
            (["%1", "--full", "--max-chars", "9"], "give only one of --max-chars and --full"),
            (["%1", "--info", "--tail", "5"], "--info prints no Entries, so it takes no selection; it takes --json"),
            (["%1", "--since", "soon"], "--since takes a time, e.g. 2h, 30m, 17:30, mon 9am or 2026-10-18T09:00:00Z"),
            (["%1", "--unknown"], CLIVerbs.usage(for: ["agent", "conversation"])),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: ["agent", "conversation"] + arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
        XCTAssertThrowsError(try CLICommand(arguments: ["topic", "status", "--conversations"], environment: ["TMUX_PANE": "%1"]))
    }

    func testAgentSendTakesAPaneAndTheTextAfterTheDashes() throws {
        let pane = try XCTUnwrap(PaneID(rawValue: "%3"))
        let cases: [([String], AgentSendInvocation)] = [
            (["%3", "--", "yes"], AgentSendInvocation(pane: pane, text: "yes", output: .text)),
            (["%3", "--conversation", "c-1", "--json", "--", "--json", "a\nb\n"],
             AgentSendInvocation(pane: pane, conversation: "c-1", text: "--json a\nb", output: .json)),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: ["agent", "send"] + arguments, environment: [:]), .agentSend(expected), "\(arguments)")
        }
        let usage = CLIVerbs.usage(for: ["agent", "send"])
        let errors: [([String], String)] = [
            ([], usage), (["%3"], usage), (["%3", "yes"], usage), (["%3", "%4", "--", "yes"], usage), (["--", "yes"], usage),
            (["@3", "--", "yes"], "agent send takes a tmux Pane id, e.g. %3"),
            (["%3", "--"], "agent send takes the text after --"),
            (["%3", "--", " \n"], "agent send takes the text after --"),
            (["%3", "--", "\u{1B}"], "agent send takes the text after --"),
            (["%3", "--conversation", "", "--", "yes"], "--conversation takes the conversation id that agent list --json prints"),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: ["agent", "send"] + arguments, environment: [:]), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testAgentApprovalTakesTheAgentAndTheHooksTimeout() throws {
        let environment = ["HOME": "/home/me"]
        let paths = MuxifyPaths(environment: environment, home: "/home/me")
        XCTAssertEqual(try CLICommand(arguments: ["agent", "approval", "--agent", "claude", "--timeout", "600"], environment: environment),
                       .agentApproval(ApprovalInvocation(agent: .claude, timeout: 600, paths: paths, environment: environment)))
        XCTAssertEqual(try CLICommand(arguments: ["agent", "approval", "--agent", "claude"], environment: environment),
                       .agentApproval(ApprovalInvocation(agent: .claude, timeout: nil, paths: paths, environment: environment)))
        XCTAssertEqual(try CLICommand(arguments: ["agent", "approval", "--agent", "codex", "--timeout", "600"], environment: environment),
                       .agentApproval(ApprovalInvocation(agent: .codex, timeout: 600, paths: paths, environment: environment)))
        let errors: [([String], String)] = [
            ([], "--agent takes claude or codex"),
            (["--agent", "pi"], "--agent takes claude or codex"),
            (["--agent", "claude", "--timeout", "0"], "--timeout takes a number of seconds above 0"),
            (["--agent", "claude", "x"], CLIVerbs.usage(for: ["agent", "approval"])),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: ["agent", "approval"] + arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testTopicCommandsRejectWhatTheShellToolRejected() {
        let inside = ["TMUX_PANE": "%7"]
        for arguments in [["topic"], ["topic", "close"], ["topic", "new", "a", "b"], ["topic", "new", " "],
                          ["topic", "new", "--directory"],
                          ["topic", "new", "--other"], ["topic", "new", "--pane"], ["topic", "add-session"], ["topic", "add-session", "-x"],
                          ["topic", "add-session", "a", "--directory", "b"], ["topic", "add", "a"], ["topic", "add-session", "a", "--"],
                          ["topic", "add-session", "a", "--base", "main"], ["topic", "add-session", "a", "--worktree", "--base"],
                          ["topic", "add-session", "a", "--worktree", "--base", "x", "--base", "y"],
                          ["topic", "add-session", "a", "--branch", "x"], ["topic", "add-session", "a", "--worktree", "--base", "x", "--branch", "y"],
                          ["topic", "new", "--worktree"], ["topic", "settle", "--base", "main"],
                          ["topic", "add-session", "a", "--remove-worktrees"], ["topic", "move", "a"],
                          ["topic", "settle", "extra"], ["topic", "move", "a", "--window", "@12"],
                          ["topic", "list", "extra"], ["topic", "show", "Fix"],
                          ["topic", "exec"], ["topic", "exec", "--"], ["topic", "exec", "pwd"], ["topic", "exec", "pwd", "--", "ls"],
                          ["topic", "exec", "--timeout", "0", "--", "pwd"], ["topic", "exec", "--timeout", "soon", "--", "pwd"],
                          ["topic", "exec", "--timeout", "-1", "--", "pwd"], ["topic", "show", "--", "pwd"],
                          ["topic", "show", "--timeout", "5"], ["topic", "status", "--stat"], ["topic", "status", "x"],
                          ["topic", "diff", "x"], ["topic", "diff", "--", "pwd"], ["topic", "show", "--stat"],
                          ["topic", "new", "--tag", "backend"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2)
                XCTAssertEqual(error.localizedDescription, CLIVerbs.usage(for: CLIVerbs.scope(of: arguments[...])), "\(arguments)")
            }
        }
        XCTAssertEqual(try CLICommand(arguments: ["topic", "new", "--help"], environment: [:]), .help(scope: ["topic", "new"]))
    }

    func testTopicTargetOptionErrorsNameTheProblem() {
        let inside = ["TMUX_PANE": "%7"]
        let cases: [([String], [String: String], String)] = [
            (["new", "--pane", "%1", "--pane", "%2"], inside, "give only one of --topic, --window and --pane"),
            (["settle", "--topic", "Fix", "--window", "@1"], inside, "give only one of --topic, --window and --pane"),
            (["settle", "--topic", "a", "--topic", "b"], inside, "give only one of --topic, --window and --pane"),
            (["settle", "--window", "%3"], inside, "--window takes a tmux Window id, e.g. @12"),
            (["settle", "--pane", "@3"], inside, "--pane takes a tmux Pane id, e.g. %3"),
            (["new", "--pane", "7"], inside, "--pane takes a tmux Pane id, e.g. %3"),
            (["settle", "--topic", ""], inside, "--topic takes the id or label of an open Topic"),
            (["new", "Fix", "--topic", "Fix"], inside, "topic new does not take --topic"),
            (["list", "--pane", "%3"], inside, "topic list does not take --pane"),
            (["new"], [:], "topic new needs a title. To move this Pane into a new Topic, use: muxify window move --new-topic [\"title\"]"),
            (["new", "--window", "@12"], inside, "topic new makes an Empty Topic and takes no Pane or Window. To move a Pane or Window "
                + "into a new Topic, use: muxify window move --new-topic [\"title\"] [--window <id> | --pane <id>]"),
            (["new", "--pane", "%3"], inside, "topic new makes an Empty Topic and takes no Pane or Window. To move a Pane or Window "
                + "into a new Topic, use: muxify window move --new-topic [\"title\"] [--window <id> | --pane <id>]"),
            (["new", "Fix", "--pane", "%3"], inside, """
                topic new makes an Empty Topic and takes no Pane or Window. To start a Session in the folder of a Pane, use two commands:
                  id=$(muxify topic new "Fix" --json | jq -r .changed.topic_id)
                  muxify topic add-session <dir> --topic "$id"
                To move a Pane or Window into a new Topic, use: muxify window move --new-topic ["title"] [--window <id> | --pane <id>]
                """),
            (["new", "Fix", "--directory", "/work", "--pane", "%3"], inside, """
                topic new makes an Empty Topic and no longer takes --directory. Use two commands:
                  id=$(muxify topic new "Fix" --json | jq -r .changed.topic_id)
                  muxify topic add-session /work --topic "$id"
                """),
            (["add-session", "tools"], [:], "not inside tmux; name the target with --topic <id|label>, --window <id> or --pane <id>"),
            (["settle"], [:], "not inside tmux; name the target with --topic <id|label>, --window <id> or --pane <id>"),
            (["show"], [:], "not inside tmux; name the target with --topic <id|label>, --window <id> or --pane <id>"),
        ]
        for (arguments, environment, message) in cases {
            XCTAssertThrowsError(try CLICommand(arguments: ["topic"] + arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testBrowserAvailabilityParsingAndStatus() async throws {
        XCTAssertEqual(try CLICommand(arguments: ["browser", "available"], environment: [:]), .browserAvailable(pane: nil))
        XCTAssertEqual(try CLICommand(arguments: ["browser", "available", "--help"]), .help(scope: ["browser", "available"]))
        XCTAssertThrowsError(try CLICommand(arguments: ["browser", "available", "extra"]))
        let outside = RecordingRunner(results: [])
        let status = try await CLICommand.browserAvailable(pane: nil).execute(using: outside)
        XCTAssertEqual(status, 1)
        XCTAssertEqual(outside.calls, [], "outside tmux the answer is no without asking tmux")
        let runner = availabilityRunner(clients: "0 100 /dev/ttys001\n", markers: ["100␟/dev/ttys001␟home␟host␟local"])
        let command = try CLICommand(arguments: ["browser", "available"], environment: ["TMUX_PANE": "%7"])
        let attached = try await command.execute(using: runner)
        XCTAssertEqual(attached, 0)
    }

    func testBrowserAvailabilityAnswersForTheServerThatAMuxifyClientIsAttachedTo() throws {
        // A plain Client with newer activity on the Pane's own Session no longer decides the answer.
        let clients = "1 999 /dev/ttys009\n0 300 /dev/ttys003\n0 100 /dev/ttys001\n"
        XCTAssertEqual(try BrowserAvailability.check(pane: "%7", using: availabilityRunner(
            clients: clients, markers: ["100␟/dev/ttys001␟home␟host␟remote"])), .remote)
        XCTAssertEqual(try BrowserAvailability.check(pane: "%7", using: availabilityRunner(
            clients: clients, markers: ["100␟/dev/ttys001␟home␟host␟remote", "300␟/dev/ttys003␟home␟host␟local"])), .local,
                       "a local Client wins, because the Mac reaches the server's pages directly")
    }

    func testBrowserAvailabilityIgnoresMarkersOfClientsThatAreNotAttached() throws {
        let clients = "1 999 /dev/ttys009\n0 100 /dev/ttys001\n"
        for marker in ["200␟/dev/ttys002␟home␟host␟local",
                       "100␟/dev/ttys005␟home␟host␟local",
                       "999␟/dev/ttys009␟home␟host␟local",
                       "100␟/dev/ttys001␟home␟host␟unknown",
                       "100"] {
            XCTAssertEqual(try BrowserAvailability.check(pane: "%7", using: availabilityRunner(clients: clients, markers: [marker])),
                           .no, marker)
        }
    }

    func testBrowserAvailabilityFailsWithStatusTwoWhenTmuxCannotBeRead() async throws {
        for results: [CLICommandResult] in [
            [.init(status: 1, output: "")],
            [.init(status: 0, output: "0 100 /dev/ttys001\n"), .init(status: 127, output: "")],
        ] {
            let runner = RecordingRunner(results: results)
            do {
                _ = try await CLICommand.browserAvailable(pane: "%7").execute(using: runner)
                XCTFail("an unreadable tmux must not answer no")
            } catch let error as CLIError {
                XCTAssertEqual(error.exitCode, 2)
            }
            XCTAssertTrue(runner.calls.allSatisfy { !$0.quiet }, "tmux's own reason reaches stderr")
        }
    }

    /// docs/configuration.md gives a shell function for a program that cannot run `muxify`. It answers as
    /// `muxify browser available` does: for the Clients and markers of each case, outside tmux, and for a tmux that
    /// cannot be read.
    func testTheShellFunctionOfTheGuideAnswersAsBrowserAvailableDoes() async throws {
        let guide = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../docs/configuration.md"), encoding: .utf8)
        let body = try XCTUnwrap(guide.components(separatedBy: "```sh\nmuxify_environment()").dropFirst().first?
            .components(separatedBy: "```").first, "the guide has no muxify_environment function")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-environment-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("check.sh")
        try ("muxify_environment()" + body).write(to: script, atomically: true, encoding: .utf8)
        // A tmux that answers from the files of the case, or fails as a tmux with no server does.
        let tmux = folder.appendingPathComponent("tmux")
        try """
            #!/bin/sh
            [ -e "$CASE/unreadable" ] && exit 1
            case "$1 $2" in
                "list-clients -F") cat "$CASE/clients" ;;
                "show-options -s") cat "$CASE/options" ;;
                "show-options -sqv") cat "$CASE/marker-$3" ;;
                *) exit 1 ;;
            esac

            """.write(to: tmux, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmux.path)

        func shell(pane: String?) throws -> (String, Int32) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path]
            process.environment = ["PATH": folder.path + ":/usr/bin:/bin", "CASE": folder.path].merging(pane.map { ["TMUX_PANE": $0] } ?? [:]) { $1 }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try output.fileHandleForReading.close()
            return (String(decoding: data, as: UTF8.self), process.terminationStatus)
        }
        func write(clients: String, markers: [String]) throws {
            let names = markers.indices.map { "@muxify_client_\($0)" }
            try clients.write(to: folder.appendingPathComponent("clients"), atomically: true, encoding: .utf8)
            try ((["ordinary value"] + names.map { $0 + " value" }).joined(separator: "\n") + "\n")
                .write(to: folder.appendingPathComponent("options"), atomically: true, encoding: .utf8)
            for (name, marker) in zip(names, markers) {
                try (marker + "\n").write(to: folder.appendingPathComponent("marker-" + name), atomically: true, encoding: .utf8)
            }
        }

        // A plain Client with newer activity, local over remote, and markers of Clients that are not attached.
        let clients = "1 999 /dev/ttys009\n0 300 /dev/ttys003\n0 100 /dev/ttys001\n1 400 client-400\n"
        for markers in [[], ["400␟client-400␟home␟host␟local␟control"], ["400␟client-400␟home␟host␟remote␟control"],
                        ["400␟client-400␟home␟host␟local"], ["100␟/dev/ttys001␟home␟host␟local␟control"],
                        ["100␟/dev/ttys001␟home␟host␟remote"], ["100␟/dev/ttys001␟home␟host␟local"],
                        ["100␟/dev/ttys001␟home␟host␟remote", "300␟/dev/ttys003␟home␟host␟local"],
                        ["200␟/dev/ttys002␟home␟host␟local"], ["100␟/dev/ttys005␟home␟host␟local"], ["999␟/dev/ttys009␟home␟host␟local"],
                        ["100␟/dev/ttys001␟home␟host␟unknown"], ["100"]] {
            try write(clients: clients, markers: markers)
            let answer = try BrowserAvailability.check(pane: "%7", using: availabilityRunner(clients: clients, markers: markers))
            let (printed, status) = try shell(pane: "%7")
            XCTAssertEqual(printed, answer.rawValue + "\n", "\(markers)")
            XCTAssertEqual(status, answer.exitCode, "\(markers)")
        }

        let outside = try await CLICommand.browserAvailable(pane: nil).execute(using: RecordingRunner(results: []))
        let (printed, status) = try shell(pane: nil)
        XCTAssertEqual(printed, "no\n")
        XCTAssertEqual(status, outside)

        try Data().write(to: folder.appendingPathComponent("unreadable"))
        do {
            _ = try await CLICommand.browserAvailable(pane: "%7").execute(using: RecordingRunner(results: [.init(status: 1, output: "")]))
            XCTFail("an unreadable tmux must not answer")
        } catch let error as CLIError {
            let (printed, status) = try shell(pane: "%7")
            XCTAssertEqual(printed, "")
            XCTAssertEqual(status, error.exitCode)
        }
    }

    private func availabilityRunner(clients: String, markers: [String]) -> RecordingRunner {
        let names = markers.indices.map { "@muxify_client_\($0) value" }
        return RecordingRunner(results: [.init(status: 0, output: clients),
                                         .init(status: 0, output: (["ordinary value"] + names).joined(separator: "\n") + "\n")]
                               + markers.map { .init(status: 0, output: $0 + "\n") })
    }

    func testProcessRunnerPreservesArgumentBoundaries() throws {
        let result = try CLIProcessRunner().run("/usr/bin/printf", arguments: ["%s\n", "a b", "x; y", "$HOME"], quiet: false)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output, "a b\nx; y\n$HOME\n")
    }
}

private final class RecordingRunner: CLICommandRunning {
    struct Call: Equatable {
        let command: String
        let arguments: [String]
        let quiet: Bool
    }

    var calls: [Call] = []
    var results: [CLICommandResult]

    init(results: [CLICommandResult]) { self.results = results }

    func run(_ command: String, arguments: [String], quiet: Bool) throws -> CLICommandResult {
        calls.append(Call(command: command, arguments: arguments, quiet: quiet))
        return results.removeFirst()
    }
}
