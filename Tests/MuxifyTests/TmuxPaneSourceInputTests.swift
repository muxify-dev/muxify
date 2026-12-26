import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What the Pane source types into its Panes, also across a break of its link, on a throwaway tmux server.
extension TmuxPaneSourceTests {
    func testTextKeysAPasteAndMouseBytesReachTheProgramAsTheyAreAndInOrder() async throws {
        let (window, id) = try await startReader()
        await attach(window)
        let paste = "a 'b' \"c\" ; #{pane_id} $HOME ~ \\ %1 { }\nnext\tline\u{1b}é 漢 😀" + String(repeating: "'\n$\\", count: 1500)
        source.send(.text(paste), to: id)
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
        XCTAssertEqual(screenCommands, ["command-prompt"])
        source.send(.keys([key("z")]), to: id)
        await expectTyped("z", in: "first")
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

        source.send(.keys([prefix]), to: id)
        scheduler.advance(by: .seconds(101))
        source.send(.keys([key("c")]), to: id)
        await expectTyped("c", in: "first")
        XCTAssertEqual(try value("#{session_windows}"), "1")

        source.send(.keys([prefix, key("y"), key("y")]), to: id)
        source.send(.keys([key("y")]), to: id)
        await eventually("the binding did not repeat") { (try? self.value("#{@ran}")) == "yyy" }
        source.send(.keys([key("u")]), to: id)
        XCTAssertEqual(screenCommands.count, 1)
        await expectTyped("c", in: "first")
    }

    func testAnOlderTmuxGetsEachKeyInTheProgram() async throws {
        makeSource(assumedVersion: "3.3")
        let (window, id) = try await startReader()
        await attach(window)
        XCTAssertTrue(source.limits.contains(.noKeyTables))
        source.send(.keys([prefix, key("d")]), to: id)
        await expectTyped("\u{2}d", in: "first")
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

    func testABindingForAPaneThatIsNotActiveIsHeldUntilSentOrDropped() async throws {
        let (window, first) = try await startReader()
        let second = try await splitReader("second")
        try server.run(["bind-key", "-n", "F5", "set-option", "-ga", "@ran", "f"])
        await attach(window)
        source.select(first)

        source.send(.keys([key(.function(5))]), to: second)
        await eventually("not held") {
            self.held(on: second) == HeldKeys(reason: .notTyped, inputs: [.keys([self.key(.function(5))])])
        }
        XCTAssertEqual(try value("#{@ran}"), "")
        source.releaseHeld(second)
        await eventually("the binding did not run") { (try? self.value("#{@ran}")) == "f" }
        XCTAssertNil(held(on: second))

        source.select(first)
        source.send(.keys([key(.function(5))]), to: second)
        await eventually("not held") { self.held(on: second) != nil }
        source.dropHeld(second)
        XCTAssertNil(held(on: second))
        source.send(.text("!"), to: second)
        await expectTyped("!", in: "second")
        await expectTyped("", in: "first")
        XCTAssertEqual(try value("#{@ran}"), "f")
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
        XCTAssertNil(held(on: second))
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

    func testAKeyThatDidNotReachTmuxBeforeABreakArrivesOnceAndEnterWaits() async throws {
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

        await eventually("Enter was not held") { self.held(on: id) == HeldKeys(reason: .riskyKeys, inputs: [.keys([self.key(.enter)])]) }
        await expectTyped("ab", in: "first")
        XCTAssertEqual(linkLosses, 1)
        source.releaseHeld(id)
        await expectTyped("ab\r", in: "first")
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
        XCTAssertNil(held(on: id))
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
        XCTAssertNil(held(on: id))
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
        await eventually("no try at once") { link.tries == 2 && scheduler.pending == 1 }
        source.send(.text("b"), to: first)
        source.send(.keys([key(.enter)]), to: first)
        source.send(.mouse(Data("lost".utf8)), to: first)
        source.select(second)
        source.send(.text("x"), to: second)
        scheduler.advance(by: .milliseconds(999))
        XCTAssertEqual(link.tries, 2)
        scheduler.advance(by: .milliseconds(1))
        await eventually("no second try") { link.tries == 3 && scheduler.pending == 1 }
        scheduler.advance(by: .milliseconds(1999))
        XCTAssertEqual(link.tries, 3)

        link.isUp = true
        scheduler.advance(by: .milliseconds(1))
        await expectTyped("ab", in: "first")
        await expectTyped("x", in: "second")
        await eventually("Enter was not held") { self.held(on: first)?.reason == .riskyKeys }
        XCTAssertEqual(linkLosses, 1)
        XCTAssertEqual(try value("#{pane_id}"), second.rawValue)
        source.releaseHeld(first)
        await expectTyped("ab\r", in: "first")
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
        await eventually("no try at once") { link.tries == 2 && scheduler.pending == 1 }
        // Too old to go again by itself.
        scheduler.advance(by: .seconds(40))
        link.isUp = true
        await eventually("not held") {
            scheduler.advance(by: .seconds(30))
            return self.held(on: id) != nil
        }
        source.dropHeld(id)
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
        await eventually("no try at once") { link.tries == 2 && scheduler.pending == 1 }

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
        await eventually("no try at once") { link.tries == 2 && scheduler.pending == 1 }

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
    /// input or output can stop first, so that tmux never gets a line, or its answer never comes.
    @MainActor private final class Link {
        enum Side { case input, output }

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
                }
                return CommandInvocation(executable: "/bin/bash", arguments: ["-c", script, real.executable] + real.arguments)
            }
        }
    }

    private func makeSource(scheduler: any Scheduler = SystemScheduler.shared, assumedVersion: String? = nil,
                            invocation: (([String]) throws -> CommandInvocation)? = nil) {
        source.close()
        source = TmuxPaneSource(invocation: invocation ?? server.invocation, scheduler: scheduler,
                                assumedVersion: assumedVersion)
        source.onEvent = { [unowned self] in events.append($0) }
    }

    /// A program that keeps each byte it gets in the file `name`.
    private func reader(_ name: String) -> String {
        let path = directory.appendingPathComponent(name).path
        return "stty raw -echo; : > \(path).ready; exec cat > \(path)"
    }

    private func reading(_ name: String, in pane: PaneID) async throws {
        let ready = directory.appendingPathComponent("\(name).ready").path
        // Also that the shell became `cat`: a key is held when the program changed under it.
        try await eventually("\(name) does not read yet") {
            try FileManager.default.fileExists(atPath: ready) && self.value("#{pane_current_command}", of: pane.rawValue) == "cat"
        }
    }

    private func startReader() async throws -> (WindowID, PaneID) {
        let window = try start(reader("first"))
        let id = try pane(window.rawValue)
        try await reading("first", in: id)
        return (window, id)
    }

    private func splitReader(_ name: String) async throws -> PaneID {
        let id = try split(reader(name))
        try await reading(name, in: id)
        return id
    }

    private func attach(_ window: WindowID) async {
        source.show(window, columns: 80, rows: 24)
        await eventually("no layout") { self.lastLayout != nil }
    }

    /// Waits until the program of `name` has read as much as `text`, which it must be.
    private func expectTyped(_ text: String, in name: String, file: StaticString = #filePath, line: UInt = #line) async {
        let url = directory.appendingPathComponent(name)
        func typed() -> Data { (try? Data(contentsOf: url)) ?? Data() }
        await eventually("\(name) did not read all of it", fail: ignoreTheTimeout) { typed().count >= text.utf8.count }
        XCTAssertEqual(String(decoding: typed(), as: UTF8.self), text, file: file, line: line)
    }

    private func clientPID() throws -> pid_t {
        try XCTUnwrap(pid_t(try server.run(["list-clients", "-F", "#{client_pid}"]).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private var prefix: TmuxKey { key("b", .control) }
    private func key(_ character: String, _ modifiers: TmuxKey.Modifiers = []) -> TmuxKey {
        TmuxKey(character: character, modifiers: modifiers)!
    }
    private func key(_ special: TmuxKey.Special) -> TmuxKey { TmuxKey(special: special)! }

    private var screenCommands: [String] {
        events.compactMap { if case .screenCommand(let command, _) = $0 { command } else { nil } }
    }

    private var layouts: Int {
        events.filter { if case .layout = $0 { true } else { false } }.count
    }

    private var linkLosses: Int {
        events.filter { if case .linkLost = $0 { true } else { false } }.count
    }

    private func held(on pane: PaneID) -> HeldKeys? {
        events.reversed().lazy.compactMap { if case .held(pane, let held) = $0 { .some(held) } else { nil } }.first ?? nil
    }
}
