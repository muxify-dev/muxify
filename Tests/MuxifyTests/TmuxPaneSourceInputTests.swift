import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What the Pane source types into its Panes, also across a break of its link, on a throwaway tmux server.
extension TmuxPaneSourceTests {
    func testInputDuringASwitchWaitsForTheNewPaneAndDropsMouseReports() async throws {
        let (window, first) = try await startReader()
        let other = try start(reader("second"))
        let second = try pane(other.rawValue)
        try await reading("second", in: second)
        await attach(window)
        source.beginSwitch(to: other)
        source.show(other, columns: 80, rows: 24)
        source.send(.keys([key("a")]), to: first)
        source.send(.text("b"), to: first)
        source.send(.mouse(Data("click".utf8)), to: first)
        source.send(.paste("c"), to: first)
        await eventually("no second screen") { !self.screens(of: second).isEmpty }
        await expectTyped("", in: "first")
        await expectTyped("", in: "second")
        source.finishSwitch(on: second)
        source.send(.text("d"), to: second)
        await expectTyped("abcd", in: "second")
        await expectTyped("", in: "first")
    }

    func testSwitchInputExpiresAtTwoSecondsAndANewPickDiscardsTheRest() async throws {
        let scheduler = VirtualScheduler()
        makeSource(scheduler: scheduler)
        let (window, first) = try await startReader()
        let other = try start(reader("second"))
        let second = try pane(other.rawValue)
        try await reading("second", in: second)
        await attach(window)
        await eventually("no first screen") { !self.screens(of: first).isEmpty }
        source.beginSwitch(to: other)
        source.show(other, columns: 80, rows: 24)
        source.sendDuringSwitch(.text("secret"))
        source.sendDuringSwitch(.keys([key("a"), key("b")]))
        await eventually("no second screen") { !self.screens(of: second).isEmpty }
        scheduler.advance(by: .milliseconds(1999))
        XCTAssertFalse(events.contains(.switchInputDropped(8)))
        scheduler.advance(by: .milliseconds(1))
        XCTAssertTrue(events.contains(.switchInputDropped(8)))
        source.sendDuringSwitch(.paste("xyz"))
        source.beginSwitch(to: window)
        source.show(window, columns: 80, rows: 24)
        XCTAssertTrue(events.contains(.switchInputDropped(3)))
        source.sendDuringSwitch(.text("ok"))
        source.finishSwitch(on: second)
        await eventually("no first screen after return") { self.lastLayout?.active == first && self.screens(of: first).count == 2 }
        source.finishSwitch(on: first)
        await expectTyped("ok", in: "first")
        await expectTyped("", in: "second")
        XCTAssertFalse(self.log.joined().contains("secret"))
        await eventually("switch timer still pending") { scheduler.pending == 0 }
    }

    func testTextKeysAPasteAndMouseBytesReachTheProgramAsTheyAreAndInOrder() async throws {
        let (window, id) = try await startReader()
        await attach(window)
        let paste = "a 'b' \"c\" ; #{pane_id} $HOME ~ \\ %1 { }\nnext\tline\u{1b}é 漢 😀" + String(repeating: "'\n$\\", count: 1500)
        source.send(.paste(paste), to: id)
        source.send(.keys([key(.up), key(.enter), key("c", .control), key(.backspace)]), to: id)
        source.send(.mouse(Data("\u{1b}[<0;1;1M".utf8)), to: id)
        var expected = paste + "\u{1b}[A\r\u{3}\u{7f}\u{1b}[<0;1;1M"
        for index in 0..<300 {
            let character = String(index % 10)
            source.send(.keys([key(character)]), to: id)
            expected += character
            guard index.isMultiple(of: 7) else { continue }
            source.send(.keys([key(.left), key(.home), key(.function(5))]), to: id)
            expected += "\u{1b}[D\u{1b}[1~\u{1b}[15~"
        }
        await expectTyped(expected, in: "first")
    }

    func testAPrefixBindingActsAndAScreenBindingIsToldAndNotTyped() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "d", "split-window", "-d", "exec sleep 600"])
        // Special keys with a binding, which must run through `-K`.
        try server.run(["bind-key", "Up", "set-option", "-ga", "@ran", "u"])
        try server.run(["bind-key", "-n", "F5", "set-option", "-ga", "@ran", "f"])
        await attach(window)

        source.send(.keys([prefix, key(.up), key(.function(5))]), to: id)
        await eventually("the bindings of special keys did not run") { (try? self.value("#{@ran}")) == "uf" }

        source.send(.keys([prefix]), to: id)
        source.send(.keys([key("d")]), to: id)
        await eventually("the binding did not run") { (try? self.value("#{window_panes}")) == "2" }

        source.send(.keys([prefix, key(":")]), to: id)
        await eventually("the screen binding was not told") { self.screenCommands == ["command-prompt"] }
        source.send(.keys([key("z")]), to: id)
        await expectTyped("z", in: "first")
    }

    /// What tmux-fingers does: its keys are in a table of its own, and no key is the prefix until it ends.
    func testAToolThatSetsTheKeyTableOfItsSessionGetsTheKeys() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "-T", "labels", "a", "set-option", "-ga", "@ran", "a"])
        try server.run(["bind-key", "-T", "labels", "p", "command-prompt"])
        try server.run(["bind-key", "-T", "labels", "Escape", "set-option -ga @ran e ; set-option -u key-table ; set-option -g prefix C-b"])
        try server.run(["bind-key", "F", "set-option -g prefix None ; set-option key-table labels"])
        try server.run(["bind-key", "y", "set-option", "-ga", "@ran", "y"])
        await attach(window)

        // At once, so before tmux says that the option changed.
        type([prefix, key("F"), key("a"), key(.escape), prefix, key("y")], into: id)
        await eventually("the keys did not run the tool's bindings") { (try? self.value("#{@ran}")) == "aey" }

        // A binding that opens a screen runs only when the source itself knows the table.
        type([prefix, key("F")], into: id)
        await eventually("the source did not read the table") {
            self.type([self.key("p")], into: id)
            return self.screenCommands.last == "command-prompt"
        }
        type([key(.escape), prefix, key("y"), key("z")], into: id)
        await eventually("the prefix did not come back") { (try? self.value("#{@ran}")) == "aeyey" }
        await expectTyped("z", in: "first")
    }

    /// tmux tells of an option up to a second late, and a tool sets the table and the prefix one after the other.
    func testKeysTypedBeforeTmuxTellsOfTheNewOptionsAreReadByThem() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "-T", "labels", "Any", "set-option", "-ga", "@ran", "k"])
        try server.run(["bind-key", "y", "set-option", "-ga", "@ran", "y"])
        for (round, state) in [("None", "labels"), ("None", "root"), ("C-b", "labels")].enumerated() {
            // The source reads `set-clipboard` with the two, so it tells when the source knows them.
            let mayCopy = round % 2 == 0
            try server.run(["set-option", "-g", "prefix", state.0, ";", "set-option", "-g", "key-table", state.1, ";",
                            "set-option", "-s", "set-clipboard", mayCopy ? "on" : "off"])
            if round == 0 { await attach(window) }
            await eventually("the source did not read \(state)") { self.source.programsMayCopy == mayCopy }
            try server.run(["set-option", "-g", "prefix", "C-b"])
            try server.run(["set-option", "-g", "key-table", "root"])
            type([key(.up), key("a"), prefix, key("y"), key(.up), key("b")], into: id)
            let ran = String(repeating: "y", count: round + 1)
            await eventually("the prefix did not work after \(state)") { (try? self.value("#{@ran}")) == ran }
            await expectTyped(String(repeating: "\u{1b}[Aa\u{1b}[Ab", count: round + 1), in: "first")
        }
    }

    func testAnotherSessionStartsItsKeysInItsOwnTable() async throws {
        let (window, _) = try await startReader()
        let other = try start(reader("second"))
        let second = try pane(other.rawValue)
        try await reading("second", in: second)
        try server.run(["bind-key", "-T", "labels", "Any", "set-option", "-ga", "@ran", "k"])
        try server.run(["set-option", "-t", window.rawValue, "key-table", "labels"])
        await attach(window)
        source.show(other, columns: 80, rows: 24)
        await eventually("no second Window") { self.lastLayout?.active == second }
        // tmux types no arrow that it looks up itself.
        type([key(.up)], into: second)
        await expectTyped("\u{1b}[A", in: "second")
    }

    func testAChangedBindingAndAChangedPrefixReachTheSource() async throws {
        let (window, id) = try await startReader()
        await attach(window)
        // A screen command that tmux itself does not run, for the tries before the source read the change.
        try server.run(["bind-key", "y", "if-shell -F 0 { command-prompt }"])
        await eventually("the new binding was not read") {
            self.source.send(.keys([self.prefix, self.key("y")]), to: id)
            return !self.screenCommands.isEmpty
        }

        try server.run(["set-option", "-g", "prefix", "C-a"])
        let before = screenCommands.count
        await eventually("the new prefix was not read") {
            self.source.send(.keys([self.key("a", .control), self.key("y")]), to: id)
            return self.screenCommands.count > before
        }
    }

    func testAPrefixIsForgottenAfterTmuxsOwnTimeoutAndARepeatingBindingStaysInItsTable() async throws {
        let scheduler = VirtualScheduler()
        makeSource(scheduler: scheduler)
        let (window, id) = try await startReader()
        // Long, so that tmux's own clock never ends either.
        try server.run(["set-option", "-s", "prefix-timeout", "100000", ";", "set-option", "-g", "repeat-time", "30000"])
        try server.run(["bind-key", "-r", "y", "set-option", "-ga", "@ran", "y"])
        try server.run(["bind-key", "-r", "u", "if-shell -F 0 { command-prompt }"])
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }

        source.send(.keys([prefix]), to: id)
        await eventually("no answer about the prefix") { scheduler.pending == 0 }
        scheduler.advance(by: .seconds(101))
        source.send(.keys([key("c")]), to: id)
        await expectTyped("c", in: "first")
        XCTAssertEqual(try value("#{session_windows}"), "1")

        source.send(.keys([prefix, key("y"), key("y")]), to: id)
        source.send(.keys([key("y")]), to: id)
        await eventually("the binding did not repeat") { (try? self.value("#{@ran}")) == "yyy" }
        source.send(.keys([key("u")]), to: id)
        await eventually("the repeated key did not run its binding") { self.screenCommands.count == 1 }
        await expectTyped("c", in: "first")
    }

    func testKeysTypedRightAfterABindingGoToThePaneThatItMadeActive() async throws {
        let (window, first) = try await startReader()
        _ = try await splitReader("second")
        try server.run(["select-pane", "-t", first.rawValue])
        await attach(window)

        type([prefix, key("o")] + "hello".map { key(String($0)) } + [key(.up), key(.enter)], into: first)
        await expectTyped("hello\u{1b}[A\r", in: "second")
        await expectTyped("", in: "first")
        XCTAssertNil(dropped(on: first))
    }

    func testKeysTypedRightAfterABindingThatWaitsOrChangesNothingOrFailsKeepTheirPaneAndOrder() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "s", "run-shell", "sleep 0.3"])
        try server.run(["bind-key", "n", "set-option", "-ga", "@ran", "n"])
        try server.run(["bind-key", "f", "select-pane", "-t", "nowhere:9"])
        await attach(window)

        type([key("a"), prefix, key("s"), key("b"), prefix, key("n"), key("c"), prefix, key("f"), key("d")], into: id)
        source.send(.paste("paste"), to: id)
        await expectTyped("abcdpaste", in: "first")
        XCTAssertEqual(try value("#{@ran}"), "n")
        XCTAssertNil(dropped(on: id))
    }

    func testKeysTypedRightAfterABindingGoToTheWindowOrThePaneThatItLeaves() async throws {
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        try server.run(["bind-key", "c", "new-window", reader("new")])
        try server.run(["bind-key", "x", "kill-pane"])
        let onEvent = source.onEvent
        source.onEvent = { [unowned self] event in
            onEvent(event)
            if case .windowChanged(let window) = event { source.show(window, columns: 80, rows: 24) }
        }
        await attach(window)

        type([prefix, key("x"), key("a"), prefix, key("c")], into: second)
        await expectTyped("a", in: "first")
        let new = directory.appendingPathComponent("new.ready").path
        await eventually("no new Window") { FileManager.default.fileExists(atPath: new) }
        type([key("b"), prefix, key("p"), key("c")], into: try XCTUnwrap(lastLayout?.active))
        await expectTyped("b", in: "new")
        await expectTyped("ac", in: "first")
        XCTAssertNil(dropped(on: first))
    }

    func testAClickAfterABindingTakesTheKeysAfterItOnly() async throws {
        let (window, first) = try await startReader()
        _ = try await splitReader("second")
        try server.run(["select-pane", "-t", first.rawValue])
        await attach(window)

        type([prefix, key("o"), key("a")], into: first)
        source.select(first)
        type([key("b")], into: first)
        await expectTyped("a", in: "second")
        await expectTyped("b", in: "first")
    }

    func testKeysAfterABindingWhoseAnswerNeverComesAreDroppedWhenTheLinkBreaks() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(invocation: link.invocation(server))
        let (window, first) = try await startReader()
        _ = try await splitReader("second")
        try server.run(["select-pane", "-t", first.rawValue])
        await attach(window)

        link.cut()
        type([prefix, key("o"), key("a"), key("b")], into: first)
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)

        await eventually("no loss notice") { self.dropped(on: first) == .keys(4) }
        await expectTyped("", in: "second")
    }

    func testKeysTypedAsAScreenClosesGoToThePaneInOrder() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "p", "command-prompt", "-p", "name", "set-option -g @named '%%'"])
        try server.run(["bind-key", "t", "choose-tree"])
        try server.run(["bind-key", "m", "display-menu", "choose", "c", "choose-tree", "mark", "k", "set-option -g @marked 1"])
        openScreens()
        await attach(window)

        // The Client has not even started when the first of these come.
        type([prefix, key("p")] + "ab".map { key(String($0)) } + [key(.enter), key("1")], into: id)
        await expectTyped("1", in: "first")
        XCTAssertEqual(try value("#{@named}"), "ab")
        type([prefix, key("t"), key(.down), key(.up), key("q"), key("2"), key(.up)], into: id)
        await expectTyped("12\u{1b}[A", in: "first")
        // An item that opens another screen, and a screen right after a screen.
        type([prefix, key("m"), key("c"), key("q"), key("3"), prefix, key("m"), key("k"), key("4")], into: id)
        await expectTyped("12\u{1b}[A34", in: "first")
        XCTAssertEqual(try value("#{@marked}"), "1")
        try await eventually("a Client stayed") { try self.server.run(["list-clients"]).split(separator: "\n").count == 1 }
        XCTAssertNil(dropped(on: id))
        XCTAssertFalse(try server.run(["show-options", "-s"]).contains("@muxify-screen"))
    }

    func testTheKeyThatClosesAPromptThatDoesNotWaitDoesNotReachTheProgram() async throws {
        let (window, id) = try await startReader()
        try server.run(["bind-key", "p", "command-prompt", "-b", "-p", "name", "set-option -g @named '%%'"])
        openScreens()
        await attach(window)

        var typed = ""
        for round in 0..<20 {
            type([prefix, key("p")] + "ab\(round % 10)".map { key(String($0)) } + [key(.enter), key(String(round % 10))], into: id)
            typed += String(round % 10)
            await expectTyped(typed, in: "first")
            XCTAssertEqual(try value("#{@named}"), "ab\(round % 10)")
        }
    }

    func testKeysTypedAfterAChoiceGoToTheSessionThatWasChosen() async throws {
        let (window, id) = try await startReader()
        try server.run(["new-session", "-d", "-s", "other", reader("other")])
        let ready = directory.appendingPathComponent("other.ready").path
        await eventually("no other Session") { FileManager.default.fileExists(atPath: ready) }
        try server.run(["bind-key", "t", "choose-tree", "-s", "-f", "#{==:#{session_name},other}"])
        openScreens()
        await attach(window)

        type([prefix, key("t"), key(.enter)] + "next".map { key(String($0)) }, into: id)
        await expectTyped("next", in: "other")
        await expectTyped("", in: "first")
    }

    func testKeysForAScreenWhoseClientNeverRanAreDropped() async throws {
        let (window, id) = try await startReader()
        openScreens { _ in CommandInvocation(executable: "/usr/bin/false", arguments: []) }
        await attach(window)

        type([prefix, key(":"), key("a"), key(.enter)], into: id)
        await eventually("no loss notice") { self.dropped(on: id) == .keys(2) }
        await expectTyped("", in: "first")
    }

    func testAScreenThatClosesWhileTheLinkIsDownLeavesNoClient() async throws {
        let link = Link()
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        try server.run(["bind-key", "t", "choose-tree"])
        openScreens()
        await attach(window)
        type([prefix, key("t")], into: id)
        try await eventually("no chooser") { try self.value("#{pane_mode}", of: id.rawValue) == "tree-mode" }
        try await eventually("no Client") { try self.server.run(["list-clients"]).split(separator: "\n").count == 2 }

        link.isUp = false
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("the link is not lost") { self.linkLosses == 1 }
        type([key("x")], into: id)
        XCTAssertEqual(dropped(on: id), .keys(1))
        try server.run(["send-keys", "-t", id.rawValue, "q"])
        link.isUp = true
        try await eventually("the Client stayed", timeout: 15) {
            try self.server.run(["list-clients", "-F", "#{client_control_mode}"]) == "1\n"
        }
        await expectTyped("", in: "first")
    }

    func testAScreenWhoseClientHadNoNameYetWhenTheLinkBrokeLeavesNoClient() async throws {
        let link = Link()
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        try server.run(["bind-key", "t", "choose-tree"])
        openScreens()
        await attach(window)
        type([prefix, key("t")], into: id)
        // No `await` until the link is gone, so the source reads nothing that tmux says of the Client.
        let opened = try (1...2000).contains { _ in try value("#{pane_mode}", of: id.rawValue) == "tree-mode" }
        XCTAssertTrue(opened, "no chooser")
        link.isUp = false
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        try server.run(["send-keys", "-t", id.rawValue, "q"])

        await eventually("the link is not lost") { self.linkLosses == 1 }
        link.isUp = true
        try await eventually("the Client stayed", timeout: 15) {
            try self.server.run(["list-clients", "-F", "#{client_control_mode}"]) == "1\n"
        }
    }

    func testAProgramMayWriteTheClipboardOnlyWhileTmuxsOptionIsOn() async throws {
        let (window, _) = try await startReader()
        await attach(window)
        XCTAssertFalse(source.programsMayCopy, "tmux's default lets no program")
        for value in ["on", "off", "on", "external"] {
            try server.run(["set-option", "-s", "set-clipboard", value])
            await eventually("the source did not follow \(value)") { self.source.programsMayCopy == (value == "on") }
        }
    }

    func testANameInTmuxsStreamRunsNoCommand() async throws {
        let ran = directory.appendingPathComponent("ran").path
        // A line that the text of a Pane could make: it closes the quotes of the command that follows the Client.
        let forge = #"{ print; fflush() } /^%client-session-changed/ { client = $2 } /^%pane-mode-changed/ && client "#
            + #"{ print "%client-session-changed " client " $0\047\t;run-shell\t\047touch\t\#(ran)"; fflush() }"#
        makeSource(invocation: { [server] arguments in
            let real = try server!.invocation(arguments)
            return CommandInvocation(executable: "/bin/bash", arguments: ["-c", #""$0" "$@" | awk "$FORGE""#.replacingOccurrences(
                of: "$FORGE", with: forge.replacingOccurrences(of: "$", with: "\\$").replacingOccurrences(of: "\"", with: "\\\"")),
                                                                       real.executable] + real.arguments)
        })
        let (window, id) = try await startReader()
        try server.run(["bind-key", "t", "choose-tree"])
        openScreens()
        await attach(window)
        type([prefix, key("t"), key(.down), key("q"), key("x")], into: id)
        await expectTyped("x", in: "first")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
    }

    func testAnOlderTmuxGetsEachKeyInTheProgram() async throws {
        makeSource(assumedVersion: "3.3")
        let (window, id) = try await startReader()
        await attach(window)
        XCTAssertTrue(source.limits.contains(.noKeyTables))
        source.send(.keys([prefix, key("d")]), to: id)
        await expectTyped("\u{2}d", in: "first")
    }

    func testAnOlderTmuxOpensNoMenuAndTheNextKeyGoesToThePane() async throws {
        makeSource(assumedVersion: "3.7")
        let (window, id) = try await startReader()
        try server.run(["bind-key", "m", "display-menu", "item", "k", "set-option -g @marked 1"])
        await attach(window)
        source.send(.keys([prefix, key("m"), key("a")]), to: id)
        await expectTyped("a", in: "first")
        XCTAssertEqual(screenCommands, [])
        XCTAssertTrue(events.contains(.missing(.noMenus, version: "3.7")))
    }

    func testAKeyTypedRightAfterASelectGoesToThatPane() async throws {
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        await attach(window)
        source.select(first)
        source.send(.text("one"), to: first)
        source.select(second)
        source.send(.text("two"), to: second)
        await expectTyped("one", in: "first")
        await expectTyped("two", in: "second")
    }

    func testABindingForAPaneThatIsNotActiveIsDropped() async throws {
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        try server.run(["bind-key", "-n", "F5", "set-option", "-ga", "@ran", "f"])
        await attach(window)
        source.select(first)

        source.send(.keys([key(.function(5))]), to: second)
        source.send(.text("a"), to: first)
        await eventually("no loss notice") { self.dropped(on: second) == .keys(1) }
        XCTAssertEqual(try value("#{@ran}"), "")
        source.send(.text("!"), to: second)
        await expectTyped("!", in: "second")
        source.send(.text("b"), to: first)
        await expectTyped("ab", in: "first")
        XCTAssertNil(dropped(on: first))
        XCTAssertEqual(try value("#{@ran}"), "")
    }

    func testKeysAndTextReachTheirPaneWhileAnotherIsActive() async throws {
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        await attach(window)
        source.select(first)
        source.send(.text("a"), to: second)
        source.send(.keys([key("b")]), to: second)
        await expectTyped("ab", in: "second")
        await expectTyped("", in: "first")
        XCTAssertNil(dropped(on: second))
    }

    func testTheClientThatTypesGivesTheWindowItsSize() async throws {
        let (window, id) = try await startReader()
        await attach(window)
        let other = TmuxPaneSource(invocation: server.invocation)
        defer { other.close() }
        other.show(window, columns: 100, rows: 30)
        await eventually("no second client") { (try? self.server.run(["list-clients"]).split(separator: "\n").count) == 2 }

        var expected = ""
        for input in [PaneInput.text("a"), .keys([key("b")])] {
            for (typist, size) in [(other, "100x30"), (source!, "80x24")] {
                typist.send(input, to: id)
                expected += input == .text("a") ? "a" : "b"
                await eventually("the size is not \(size)") { (try? self.value("#{window_width}x#{window_height}")) == size }
            }
        }
        await expectTyped(expected, in: "first")
    }

    func testEnterDropsAllUnconfirmedKeysAfterABreak() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        source.send(.text("a"), to: id)
        await expectTyped("a", in: "first")

        link.cut()
        source.send(.text("b"), to: id)
        source.send(.keys([key(.enter)]), to: id)
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)

        await eventually("no loss notice") { self.dropped(on: id) == .keys(2) }
        await expectTyped("a", in: "first")
        XCTAssertEqual(linkLosses, 1)
        source.send(.text("z"), to: id)
        await expectTyped("az", in: "first")
    }

    func testAPrefixAloneMakesTheUnconfirmedQueueUnsafe() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        link.cut()
        type([key("a"), prefix], into: id)
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no loss notice") { self.dropped(on: id) == .keys(2) }
        type([key("z")], into: id)
        await expectTyped("z", in: "first")
    }

    func testARemovedBindingNeverBecomesPlainTextAfterABreak() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        try server.run(["bind-key", "-n", "x", "display-message", "one"])
        await attach(window)
        link.cut()
        type([key("x")], into: id)
        try server.run(["unbind-key", "-n", "x"])
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no loss notice") { self.dropped(on: id) == .keys(1) }
        source.send(.text("z"), to: id)
        await expectTyped("z", in: "first")
    }

    func testAPlainPasteDoesNotGoAgainAfterABreak() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        link.cut()
        source.send(.paste("abc"), to: id)
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no paste notice") { self.dropped(on: id) == .paste }
        source.send(.text("z"), to: id)
        await expectTyped("z", in: "first")
    }

    func testAKeyThatTmuxTypedBeforeABreakIsNotTypedAgain() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .output)
        makeSource(invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        link.cut()
        source.send(.text("a"), to: id)
        source.send(.keys([key(.enter)]), to: id)
        await expectTyped("a\r", in: "first")

        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no new client") { self.layouts == 2 }
        source.send(.text("z"), to: id)
        await expectTyped("a\rz", in: "first")
        XCTAssertNil(dropped(on: id))
    }

    func testBreaksAtAnyMomentLoseNoKeyAndTypeNoneTwice() async throws {
        let (window, id) = try await startReader()
        await attach(window)
        var expected = ""
        for round in 0..<12 {
            let client = try clientPID()
            let character = String(UnicodeScalar(UInt8(ascii: "a") + UInt8(round)))
            source.send(.text(character), to: id)
            expected += character
            // Each further round trip to tmux lets the client and the server get a little further.
            for _ in 0..<(round % 4) { _ = try value("#{pid}") }
            XCTAssertEqual(kill(client, SIGKILL), 0)
            await eventually("no new client") { self.layouts == round + 2 }
        }
        await expectTyped(expected, in: "first")
        XCTAssertNil(dropped(on: id))
    }

    func testKeysTypedWhileTheLinkIsDownGoWhenItIsUpAgain() async throws {
        let scheduler = VirtualScheduler()
        let link = Link()
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        await attach(window)
        source.select(first)
        source.send(.text("a"), to: first)
        await expectTyped("a", in: "first")

        link.isUp = false
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        // At once after a client that attached, then after 1 s, then 2 s.
        await eventually("no try at once") { link.tries == 2 && self.waitsToTryAgain }
        XCTAssertFalse(events.contains(.reconnecting(host: "Local")))
        source.send(.text("b"), to: first)
        XCTAssertTrue(events.contains(.reconnecting(host: "Local")))
        source.send(.keys([key(.enter)]), to: first)
        source.send(.mouse(Data("lost".utf8)), to: first)
        source.select(second)
        source.send(.text("x"), to: second)
        scheduler.advance(by: .milliseconds(999))
        XCTAssertEqual(link.tries, 2)
        scheduler.advance(by: .milliseconds(1))
        await eventually("no second try") { link.tries == 3 && self.waitsToTryAgain }
        scheduler.advance(by: .milliseconds(1999))
        XCTAssertEqual(link.tries, 3)

        link.isUp = true
        scheduler.advance(by: .milliseconds(1))
        await expectTyped("a", in: "first")
        await expectTyped("x", in: "second")
        await eventually("no loss notice") { self.dropped(on: first) == .keys(2) }
        XCTAssertEqual(linkLosses, 1)
        XCTAssertEqual(try value("#{pane_id}"), second.rawValue)
    }

    func testKeysDroppedWhileTheLinkIsDownNeverArrive() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)

        // tmux has the line of neither key when the link breaks.
        link.cut()
        source.send(.keys([key(.enter)]), to: id)
        link.isUp = false
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no try at once") { link.tries == 2 && self.waitsToTryAgain }
        // Too old to go again by itself.
        scheduler.advance(by: .seconds(40))
        link.isUp = true
        let tries = link.tries
        await eventually("no new client") {
            // Not on while the new client attaches: that time is real, and a client that takes long is replaced.
            if link.tries == tries { scheduler.advance(by: .seconds(1)) }
            return link.tries > tries
        }
        await eventually("no loss notice") { self.dropped(on: id) == .keys(1) }
        source.send(.text("z"), to: id)
        await expectTyped("z", in: "first")
    }

    func testAServerThatEndsDuringABreakEndsTheSourceOnce() async throws {
        let scheduler = VirtualScheduler()
        let link = Link()
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, _) = try await startReader()
        await attach(window)
        link.isUp = false
        XCTAssertEqual(kill(try clientPID(), SIGKILL), 0)
        await eventually("no try at once") { link.tries == 2 && self.waitsToTryAgain }

        try server.run(["kill-server"])
        link.isUp = true
        scheduler.advance(by: .seconds(1))
        await eventually("no end") { !self.ends.isEmpty }
        scheduler.advance(by: .seconds(120))
        XCTAssertEqual(ends.count, 1)
        XCTAssertEqual(link.tries, 3)
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testACloseDuringABreakLeavesNothing() async throws {
        let scheduler = VirtualScheduler()
        let link = Link()
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        let client = try clientPID()
        link.isUp = false
        XCTAssertEqual(kill(client, SIGKILL), 0)
        await eventually("no try at once") { link.tries == 2 && self.waitsToTryAgain }

        source.close()
        events = []
        link.isUp = true
        source.send(.text("late"), to: id)
        source.show(window, columns: 90, rows: 24)
        scheduler.advance(by: .seconds(120))
        XCTAssertEqual(link.tries, 2)
        XCTAssertEqual(events, [])
        XCTAssertEqual(try server.run(["list-clients"]), "")
        await eventually("the client stayed") { kill(client, 0) != 0 }
        await expectTyped("", in: "first")
    }

    // MARK: -

    /// The way to the server, which a test can cut: a client then fails as SSH does. With `deaf`, the first client's
    /// input or output can stop first, so that tmux never gets a line, or its answer never comes. With `.screens`, tmux
    /// refuses each read of a screen until `mend`.
    @MainActor final class Link {
        enum Side { case input, output, screens, layouts, afterScreens }

        var isUp = true
        var tries = 0
        private let deaf: String?
        private let side: Side

        init(deaf: String? = nil, side: Side = .input) {
            self.deaf = deaf
            self.side = side
        }

        func cut() {
            XCTAssertTrue(FileManager.default.createFile(atPath: deaf!, contents: nil))
        }

        func mend() throws { try FileManager.default.removeItem(atPath: deaf!) }

        func invocation(_ server: TmuxServer) -> ([String]) throws -> CommandInvocation {
            { [self] arguments in
                tries += 1
                guard isUp else {
                    return CommandInvocation(executable: "/bin/sh", arguments: ["-c", "echo 'Connection refused' >&2; exit 255"])
                }
                let real = try server.invocation(arguments)
                guard tries == 1, let deaf else { return real }
                let filter = #"while IFS= read -r line; do [ -e \#(deaf) ] || printf '%s\n' "$line"; done"#
                let script = switch side {
                case .input: #"exec "$0" "$@" < <(exec 2>/dev/null; \#(filter))"#
                case .output: #""$0" "$@" | \#(filter)"#
                case .layouts: #"exec "$0" "$@" < <(exec 2>/dev/null; while IFS= read -r line; do [ -e \#(deaf) ] && line=${line//window_visible_layout/refused}; printf '%s\n' "$line"; done)"#
                // Holds the line after the captures, and says so in a file.
                case .afterScreens: #"exec "$0" "$@" < <(exec 2>/dev/null; while IFS= read -r line; do if [ -n "$held" ]; then while [ -e \#(deaf) ]; do : > \#(deaf).holds; sleep 0.05; done; held=; fi; [[ $line == *capture-pane* ]] && held=1; printf '%s\n' "$line"; done)"#
                case .screens: #"exec "$0" "$@" < <(exec 2>/dev/null; while IFS= read -r line; do [ -e \#(deaf) ] && line=${line//capture-pane/refused}; printf '%s\n' "$line"; done)"#
                }
                return CommandInvocation(executable: "/bin/bash", arguments: ["-c", script, real.executable] + real.arguments)
            }
        }
    }

    func makeSource(scheduler: any Scheduler = SystemScheduler.shared, assumedVersion: String? = nil,
                    invocation: (([String]) throws -> CommandInvocation)? = nil) {
        source.close()
        source = TmuxPaneSource(invocation: invocation ?? server.invocation, scheduler: scheduler,
                                assumedVersion: assumedVersion, report: { [unowned self] in log.append($0) })
        source.onEvent = { [unowned self] in events.append($0) }
    }

    /// The last client is gone, and the next one starts later.
    private var waitsToTryAgain: Bool { log.last?.contains("the next one starts in") ?? false }

    /// A program that keeps each byte it gets in the file `name`.
    func reader(_ name: String) -> String {
        let path = directory.appendingPathComponent(name).path
        return "stty raw -echo; : > \(path).ready; exec cat > \(path)"
    }

    func reading(_ name: String, in pane: PaneID) async throws {
        let ready = directory.appendingPathComponent("\(name).ready").path
        try await eventually("\(name) does not read yet") {
            try FileManager.default.fileExists(atPath: ready) && self.value("#{pane_current_command}", of: pane.rawValue) == "cat"
        }
    }

    func startReader() async throws -> (WindowID, PaneID) {
        let window = try start(reader("first"))
        let id = try pane(window.rawValue)
        try await reading("first", in: id)
        return (window, id)
    }

    func splitReader(_ name: String) async throws -> PaneID {
        let id = try split(reader(name))
        try await reading(name, in: id)
        return id
    }

    func attach(_ window: WindowID) async {
        source.show(window, columns: 80, rows: 24)
        await eventually("no layout") { self.lastLayout != nil }
    }

    /// Waits until the program of `name` has read as much as `text`, which it must be.
    func expectTyped(_ text: String, in name: String, file: StaticString = #filePath, line: UInt = #line) async {
        let url = directory.appendingPathComponent(name)
        func typed() -> Data { (try? Data(contentsOf: url)) ?? Data() }
        await eventually("\(name) did not read all of it", fail: ignoreTheTimeout) { typed().count >= text.utf8.count }
        XCTAssertEqual(String(decoding: typed(), as: UTF8.self), text, file: file, line: line)
    }

    func clientPID() throws -> pid_t {
        try XCTUnwrap(pid_t(try server.run(["list-clients", "-F", "#{?client_control_mode,#{client_pid},}"]).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Does what the owner does: shows the Window that tmux moved to, and runs the temporary Client of each screen
    /// command, on a terminal of its own.
    private func openScreens(_ terminal: ((CommandInvocation) -> CommandInvocation)? = nil) {
        let onEvent = source.onEvent
        source.onEvent = { [unowned self] event in
            onEvent(event)
            if case .windowChanged(let window) = event { source.show(window, columns: 80, rows: 24) }
            guard case .screenCommand(let command, _) = event, let real = source.openScreen(for: command)?.invocation else { return }
            let invocation = terminal?(real)
                ?? CommandInvocation(executable: "/usr/bin/script", arguments: ["-q", "/dev/null", real.executable] + real.arguments)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: invocation.executable)
            process.arguments = invocation.arguments
            process.environment = ProcessInfo.processInfo.environment.merging(["TERM": "xterm-256color"]) { $1 }
            process.environment?["TMUX"] = nil
            // Open for as long as the Client runs: at an end, `script` types one into it.
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.terminationHandler = { [weak self] _ in
                withExtendedLifetime(input) {}
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.source.screenClosed() } }
            }
            do { try process.run() } catch { XCTFail("no Client: \(error)") }
        }
    }

    /// One key for each call, with no wait between them, as the Surface with Focus gives them.
    func type(_ keys: [TmuxKey], into pane: PaneID) {
        keys.forEach { source.send(.keys([$0]), to: pane) }
    }

    var prefix: TmuxKey { key("b", .control) }
    func key(_ character: String, _ modifiers: TmuxKey.Modifiers = []) -> TmuxKey {
        TmuxKey(character: character, modifiers: modifiers)!
    }
    func key(_ special: TmuxKey.Special) -> TmuxKey { TmuxKey(special: special)! }

    private var screenCommands: [String] {
        events.compactMap { if case .screenCommand(let command, _) = $0 { command } else { nil } }
    }

    var layouts: Int {
        events.filter { if case .layout = $0 { true } else { false } }.count
    }

    var linkLosses: Int {
        events.filter { if case .linkLost = $0 { true } else { false } }.count
    }

    func dropped(on pane: PaneID) -> DroppedInput.What? {
        for case .dropped(let input) in events.reversed() where input.pane == pane { return input.what }
        return nil
    }
}
