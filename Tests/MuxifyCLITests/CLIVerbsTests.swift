import XCTest
@testable import MuxifyCLI
import MuxifyCore

final class CLIVerbsTests: XCTestCase {
    /// A mirror names a `CLIVerbPath`, so each path must have exactly one verb to run.
    func testEachVerbPathHasExactlyOneVerb() {
        let paths = CLIVerbs.all.map(\.path)
        XCTAssertEqual(paths.count, Set(paths).count, "\(paths)")
        XCTAssertEqual(Set(paths).symmetricDifference(CLIVerbPath.allCases).map(\.rawValue).sorted(), [], "a path with no verb, or a verb with no path")
    }

    /// The options that a synopsis shows are the options that its verb reads, and the reverse.
    func testEachSynopsisShowsTheOptionsThatItsVerbReads() throws {
        let option = try NSRegularExpression(pattern: "--[a-z][a-z-]*")
        for verb in CLIVerbs.all {
            let synopsis = verb.synopsis as NSString
            let shown = Set(option.matches(in: verb.synopsis, range: NSRange(location: 0, length: synopsis.length))
                .map { synopsis.substring(with: $0.range) })
            let read = Set(verb.options.map(\.name))
            let targets = Set(verb.targets.map(\.rawValue))
            XCTAssertEqual(shown.subtracting(targets), read, verb.path.rawValue)
        }
    }

    func testAReopenThatMadeWorktreesAgainNamesEachOneAfterTheTopicsIdAndInJson() throws {
        let change = TopicChange(topicID: "5c1e", madeWorktrees: [MadeWorktree(path: "/w/app/ship-2", branch: "ship")])
        XCTAssertEqual(try RequestInvocation.reply(to: .changed(change), output: .text).stdout,
                       "5c1e\nMade the Worktree /w/app/ship-2 again on ship\n", "the id stays on the first line")
        XCTAssertEqual(try RequestInvocation.reply(to: .changed(TopicChange(topicID: "5c1e")), output: .text).stdout, "5c1e\n")
        let json = try RequestInvocation.reply(to: .changed(change), output: .json).stdout
        XCTAssertTrue(json.contains(#""made_worktrees":[{"branch":"ship","path":"/w/app/ship-2"}]"#), json)
    }

    func testRequestVerbsOfUnitTwoBuildTheirCommandOrNameTheProblem() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func request(_ command: RequestInvocation.Command, target: EnvironmentTarget? = nil) -> CLICommand {
            .request(RequestInvocation(command: command, target: target, caller: caller, output: .text, paths: paths))
        }
        let cases: [([String], CLICommand)] = [
            (["topic", "rename", "New title"], request(.rename(title: "New title"))),
            (["topic", "open"], request(.open)),
            (["topic", "open", "--topic", "Fix"], request(.open, target: .topic(.named("Fix")))),
            (["topic", "reopen", "--topic", "Fix"], request(.reopen(), target: .topic(.named("Fix")))),
            (["topic", "reopen", "--board-session", "board-1"], request(.reopen(), target: .boardSession("board-1"))),
            (["topic", "start-fresh", "--topic", "Fix"], request(.startFresh(), target: .topic(.named("Fix")))),
            (["topic", "start-fresh", "--board-session", "board-1"], request(.startFresh(), target: .boardSession("board-1"))),
            (["topic", "reopen", "--topic", "Fix", "--recreate-worktrees"], request(.reopen(recreateWorktrees: true), target: .topic(.named("Fix")))),
            (["topic", "start-fresh", "--recreate-worktrees", "--topic", "Fix"], request(.startFresh(recreateWorktrees: true), target: .topic(.named("Fix")))),
            (["session", "remove-from-topic"], request(.removeSessionFromTopic(kill: false, removeWorktree: false))),
            (["session", "remove-from-topic", "--kill", "--remove-worktree", "--session", "$4"],
             request(.removeSessionFromTopic(kill: true, removeWorktree: true), target: .session(SessionID(rawValue: "$4")!))),
            (["session", "remove-from-topic", "--session", "gs/fix"],
             request(.removeSessionFromTopic(kill: false, removeWorktree: false), target: .sessionName("gs/fix"))),
            (["window", "remove-from-topic", "--new-session"], request(.removeWindowFromTopic(session: nil))),
            (["window", "remove-from-topic", "--session", "notes", "--window", "@12"],
             request(.removeWindowFromTopic(session: "notes"), target: .window(WindowID(rawValue: "@12")!))),
            (["window", "move", "--topic", "Fix", "--session", "notes"], request(.moveWindow(topic: "Fix", session: "notes", newSession: false))),
            (["window", "move", "--topic", "Fix", "--new-session", "--window", "@12"],
             request(.moveWindow(topic: "Fix", session: nil, newSession: true), target: .window(WindowID(rawValue: "@12")!))),
            (["window", "zoom"], request(.zoomPane)),
            (["window", "zoom", "--pane", "%3"], request(.zoomPane, target: .pane(PaneID(rawValue: "%3")!))),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: arguments, environment: inside), expected, "\(arguments)")
        }
        let errors: [([String], String)] = [
            (["topic", "rename"], CLIVerbs.usage(for: ["topic", "rename"])),
            (["topic", "rename", " "], CLIVerbs.usage(for: ["topic", "rename"])),
            (["topic", "reopen"],
             "topic reopen takes the Topic: --topic <id|label>, or the Board Session: --board-session <id>. A Dormant or Settled Topic has no Pane."),
            (["topic", "reopen", "--pane", "%3"], "topic reopen does not take --pane; name the target with --topic <id|label> or --board-session <id>"),
            (["topic", "start-fresh"],
             "topic start-fresh takes the Topic: --topic <id|label>, or the Board Session: --board-session <id>. A Dormant or Settled Topic has no Pane."),
            (["topic", "start-fresh", "--pane", "%3"], "topic start-fresh does not take --pane; name the target with --topic <id|label> or --board-session <id>"),
            (["session", "remove-from-topic", "--remove-worktree"], CLIVerbs.usage(for: ["session", "remove-from-topic"])),
            (["session", "remove-from-topic", "--window", "@1"], CLIVerbs.usage(for: ["session", "remove-from-topic"])),
            (["window", "move", "--topic", "Fix", "--session", "notes", "--new-session"], CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "--topic", "Fix", "--session", ""], CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "--new-topic", "--session", "notes"], CLIVerbs.usage(for: ["window", "move"])),
            (["window", "zoom", "extra"], CLIVerbs.usage(for: ["window", "zoom"])),
            (["window", "remove-from-topic"],
             "window remove-from-topic takes the destination: --session <name|id> of a No Topic Session, or --new-session"),
            (["window", "remove-from-topic", "--session", "a", "--new-session"],
             "window remove-from-topic takes the destination: --session <name|id> of a No Topic Session, or --new-session"),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testWindowNewTakesOneTargetAndTheCommandAfterTheDashes() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func request(_ command: [String]?, directory: String? = nil, target: EnvironmentTarget? = nil,
                     output: RequestInvocation.Output = .text) -> CLICommand {
            .request(RequestInvocation(command: .newWindow(command: command, directory: directory), target: target, caller: caller, output: output, paths: paths))
        }
        XCTAssertEqual(try CLICommand(arguments: ["window", "new"], environment: inside), request(nil))
        XCTAssertEqual(try CLICommand(arguments: ["window", "new", "--dir", "../gs", "--topic", "5c1e"], environment: inside),
                       request(nil, directory: "../gs", target: .topic(.named("5c1e"))))
        XCTAssertEqual(try CLICommand(arguments: ["window", "new", "--topic", "5c1e", "--json", "--", "claude", "Read x.md", "--json"],
                                      environment: inside), request(["claude", "Read x.md", "--json"], target: .topic(.named("5c1e")), output: .json))
        XCTAssertEqual(try CLICommand(arguments: ["window", "new", "--session", "$7"], environment: inside),
                       request(nil, target: .session(SessionID(rawValue: "$7")!)))
        for arguments in [["window", "new", "--"], ["window", "new", "pwd"], ["window", "new", "--dir"], ["window", "new", "--dir", ""], ["window", "new", "--topic", "a", "--pane", "%1"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testSessionNewTakesTheFolderAndAName() throws {
        let environment = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: environment, home: "/home/me")
        XCTAssertEqual(try CLICommand(arguments: ["session", "new", "/work", "--name", "debug", "--json"], environment: environment),
                       .request(RequestInvocation(command: .newSession(directory: "/work", name: "debug"), target: nil, caller: nil,
                                                  output: .json, paths: paths)))
        XCTAssertEqual(try CLICommand(arguments: ["session", "new", "/work", "--", "claude", "Read x.md", "--name", "y"], environment: environment),
                       .request(RequestInvocation(command: .newSession(directory: "/work", name: nil, command: ["claude", "Read x.md", "--name", "y"]),
                                                  target: nil, caller: nil, output: .text, paths: paths)))
        for arguments in [["session", "new"], ["session", "new", "a", "b"], ["session", "new", "a", "--name", ""], ["session", "new", "a", "--pane", "%1"],
                          ["session", "new", "a", "--"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: environment), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testPinAndMoveTakeTheirCardAndMoveTakesOneDirection() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func request(_ command: RequestInvocation.Command, target: EnvironmentTarget? = nil) -> CLICommand {
            .request(RequestInvocation(command: command, target: target, caller: caller, output: .text, paths: paths))
        }
        let cases: [([String], CLICommand)] = [
            (["topic", "pin"], request(.pin(true))),
            (["topic", "unpin", "--topic", "Fix"], request(.pin(false), target: .topic(.named("Fix")))),
            (["topic", "pin", "--board-session", "s1"], request(.pin(true), target: .boardSession("s1"))),
            (["topic", "unpin", "--session", "notes"], request(.pin(false), target: .sessionName("notes"))),
            (["topic", "move", "up"], request(.moveCard(.up))),
            (["topic", "move", "down", "--topic", "Fix"], request(.moveCard(.down), target: .topic(.named("Fix")))),
            (["topic", "move", "--trade-with", "Next"], request(.tradeCard(with: .topic("Next")))),
            (["topic", "move", "--trade-with-session", "notes", "--topic", "Fix"],
             request(.tradeCard(with: .session("notes")), target: .topic(.named("Fix")))),
            (["topic", "move", "--before", "Next"], request(.placeCard(next: .topic("Next"), after: false))),
            (["topic", "move", "--after-session", "notes", "--topic", "Fix"],
             request(.placeCard(next: .session("notes"), after: true), target: .topic(.named("Fix")))),
            (["session", "move", "up", "--session", "notes"], request(.moveSession(.up), target: .sessionName("notes"))),
            (["session", "move", "down"], request(.moveSession(.down))),
            (["session", "move", "--new-topic", "--session", "notes"], request(.moveWholeSession(to: .newTopic(title: "")), target: .sessionName("notes"))),
            (["session", "move", "--new-topic", "Notes work"], request(.moveWholeSession(to: .newTopic(title: "Notes work")))),
            (["session", "move", "--topic", "Fix", "--pane", "%3"],
             request(.moveWholeSession(to: .topic("Fix")), target: .pane(try XCTUnwrap(PaneID(rawValue: "%3"))))),
            (["topic", "sort-sessions", "--topic", "Fix"], request(.sortSessions, target: .topic(.named("Fix")))),
            (["topic", "replace-from-bench", "--with", "Next"], request(.replaceFromBench(with: .topic("Next")))),
            (["topic", "unbench"], request(.unbench)),
            (["topic", "unbench", "--session", "notes"], request(.unbench, target: .sessionName("notes"))),
            (["topic", "make-guest", "--topic", "Fix"], request(.makeGuest, target: .topic(.named("Fix")))),
            (["board", "bench-line", "up"], request(.moveBenchLine(.up))),
            (["board", "bench-line", "down"], request(.moveBenchLine(.down))),
            (["board", "bench-line", "--after", "Fix"], request(.moveBenchLine(.after(.topic("Fix"))))),
            (["board", "bench-line", "--after-session", "notes"], request(.moveBenchLine(.after(.session("notes"))))),
            (["board", "bench-line", "--after-board-session", "g1"], request(.moveBenchLine(.after(.boardSession("g1"))))),
            (["topic", "choose-unbenched", "--topic", "B", "--session", "notes", "--topic", "A"],
             request(.chooseUnbenched([.topic("B"), .session("notes"), .topic("A")]))),
            (["topic", "replace-from-bench", "--with", "Next", "--board-session", "g1"],
             request(.replaceFromBench(with: .topic("Next")), target: .boardSession("g1"))),
            (["topic", "choose-unbenched", "--board-session", "g1", "--topic", "A"], request(.chooseUnbenched([.boardSession("g1"), .topic("A")]))),
        ]
        for (arguments, expected) in cases {
            XCTAssertEqual(try CLICommand(arguments: arguments, environment: inside), expected, "\(arguments)")
        }
        XCTAssertThrowsError(try CLICommand(arguments: ["topic", "replace-from-bench", "--with-session", "notes"], environment: inside)) {
            XCTAssertTrue("\($0)".contains("no Board Session is on the Bench"), "\($0)")
        }
        XCTAssertThrowsError(try CLICommand(arguments: ["topic", "choose-unbenched"], environment: inside), "no card chosen") { error in
            XCTAssertEqual((error as? CLIError)?.exitCode, 2)
            XCTAssertTrue("\(error)".contains("at least one card"), "\(error)")
        }
        // The verbs of the Board before the Bench line fail with an error that names the new verb (ADR 0106).
        for (arguments, named) in [(["topic", "fill-place", "2"], "topic unbench"), (["topic", "fill-place"], "topic unbench"),
                                   (["topic", "choose-in-play", "--topic", "A"], "topic choose-unbenched"),
                                   (["topic", "choose-in-play"], "topic choose-unbenched"),
                                   (["topic", "move", "--before-place", "cd69b134"], "board bench-line"),
                                   (["topic", "move", "--after-place", "cd69b134"], "board bench-line")] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertTrue("\(error)".contains(named), "\(arguments): \(error)")
            }
        }
        for arguments in [["topic", "pin", "now"], ["topic", "move"], ["topic", "move", "left"], ["topic", "move", "up", "down"],
                          ["topic", "move", "up", "--trade-with", "Next"], ["topic", "move", "--trade-with", ""],
                          ["topic", "move", "--trade-with", "A", "--trade-with-session", "notes"],
                          ["topic", "move", "--before", "A", "--after", "B"], ["topic", "move", "--before", "A", "--trade-with", "B"],
                          ["topic", "move", "up", "--before", "A"], ["topic", "move", "--after", ""], ["topic", "move", "--before", "A", "B"],
                          ["board", "bench-line"], ["board", "bench-line", "sideways"], ["board", "bench-line", "up", "down"],
                          ["board", "bench-line", "up", "--after", "A"], ["board", "bench-line", "--after", ""],
                          ["board", "bench-line", "--after", "A", "--after-session", "b"], ["board", "bench-line", "up", "--topic", "A"],
                          ["topic", "unbench", "--board-session", "g1"], ["topic", "unbench", "now"],
                          ["session", "move", "up", "--window", "@1"], ["session", "move", "up", "--topic", "Fix"],
                          ["session", "move", "--new-topic", "--window", "@1"], ["session", "move", "--new-topic", "a", "b"],
                          ["session", "move", "--topic", "Fix", "--new-topic"], ["session", "move", "--topic", ""],
                          ["topic", "replace-from-bench"], ["topic", "replace-from-bench", "Next"],
                          ["topic", "replace-from-bench", "--with", "Next", "--with-session", "notes"],
                          ["topic", "replace-from-bench", "--with", "A", "--with", "B"], ["topic", "replace-from-bench", "--with", ""],
                          ["topic", "choose-unbenched", "A"], ["topic", "choose-unbenched", "--topic", ""],
                          ["topic", "choose-unbenched", "--window", "@1"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testTopicForgetSettledTakesWholeDaysOfOneOrMoreAndNoTarget() throws {
        let outside = ["XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: outside, home: "/home/me")
        func request(_ days: Int?) -> CLICommand {
            .request(RequestInvocation(command: .forgetSettled(olderThan: days), target: nil, caller: nil, output: .text, paths: paths))
        }
        XCTAssertEqual(try CLICommand(arguments: ["topic", "forget-settled"], environment: outside), request(nil))
        XCTAssertEqual(try CLICommand(arguments: ["topic", "forget-settled", "--older-than", "1"], environment: outside), request(1))
        XCTAssertEqual(try CLICommand(arguments: ["topic", "forget-settled", "--older-than", "30"], environment: outside), request(30))
        for arguments in [["topic", "forget-settled", "--older-than", "0"], ["topic", "forget-settled", "--older-than", "-3"],
                          ["topic", "forget-settled", "--older-than", "2.5"], ["topic", "forget-settled", "--older-than", "two"],
                          ["topic", "forget-settled", "--older-than"], ["topic", "forget-settled", "14"],
                          ["topic", "forget-settled", "--topic", "Fix"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: outside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testTopicNoteSetsTheNoteOrClearsItButNeverBoth() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        func request(_ note: String?, target: EnvironmentTarget? = nil) -> CLICommand {
            .request(RequestInvocation(command: .note(note), target: target, caller: caller, output: .text, paths: paths))
        }
        XCTAssertEqual(try CLICommand(arguments: ["topic", "note", "Waiting on Ana's review"], environment: inside), request("Waiting on Ana's review"))
        XCTAssertEqual(try CLICommand(arguments: ["topic", "note", "--clear", "--topic", "Fix"], environment: inside),
                       request(nil, target: .topic(.named("Fix"))))
        for arguments in [["topic", "note"], ["topic", "note", " "], ["topic", "note", "a", "b"], ["topic", "note", "a", "--clear"]] {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
            }
        }
    }

    func testWindowMoveTakesAnAnchorWindowAsOneMoreDestination() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let paths = MuxifyPaths(environment: inside, home: "/home/me")
        let caller = try XCTUnwrap(PaneID(rawValue: "%7"))
        let three = try XCTUnwrap(WindowID(rawValue: "@3")), five = try XCTUnwrap(WindowID(rawValue: "@5"))
        func request(_ placement: WindowPlacement, target: EnvironmentTarget? = nil, output: RequestInvocation.Output = .text) -> CLICommand {
            .request(RequestInvocation(command: .placeWindow(placement), target: target, caller: caller, output: output, paths: paths))
        }
        XCTAssertEqual(try CLICommand(arguments: ["window", "move", "--before", "@3"], environment: inside), request(.before(three)))
        XCTAssertEqual(try CLICommand(arguments: ["window", "move", "--after", "@3", "--window", "@5", "--json"], environment: inside),
                       request(.after(three), target: .window(five), output: .json))
        let oneDestination = "window move takes one destination: --topic <id|label>, --new-topic [\"title\"], --new-window [\"title\"], "
            + "--before <window> or --after <window>"
        let errors: [([String], String)] = [
            (["window", "move", "--before", "@3", "--after", "@4"], oneDestination),
            (["window", "move", "--before", "@3", "--topic", "Fix"], oneDestination),
            (["window", "move", "--before", "3"], "--before takes a tmux Window id, e.g. @3"),
            (["window", "move", "--after", "%3"], "--after takes a tmux Window id, e.g. @3"),
            (["window", "move", "--before", "@3", "--session", "notes"], CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "--before", "@3", "--new-session"], CLIVerbs.usage(for: ["window", "move"])),
            (["window", "move", "--before", "@3", "title"], CLIVerbs.usage(for: ["window", "move"])),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }

    func testSessionMoveTakesOneDestination() throws {
        let inside = ["TMUX_PANE": "%7", "XDG_STATE_HOME": "/state", "HOME": "/home/me"]
        let oneDestination = "session move takes one destination: up, down, --topic <id|label> or --new-topic [\"title\"]"
        let errors: [([String], String)] = [
            (["session", "move", "--topic", "Fix", "--new-topic"], oneDestination),
            (["session", "move", "up", "--topic", "Fix"], oneDestination),
            (["session", "move", "--new-topic", "--window", "@1"], CLIVerbs.usage(for: ["session", "move"])),
            (["session", "move", "--topic", ""], "--topic takes the id or label of an open Topic"),
        ]
        for (arguments, message) in errors {
            XCTAssertThrowsError(try CLICommand(arguments: arguments, environment: inside), "\(arguments)") { error in
                XCTAssertEqual((error as? CLIError)?.exitCode, 2, "\(arguments)")
                XCTAssertEqual(error.localizedDescription, message, "\(arguments)")
            }
        }
    }
}
