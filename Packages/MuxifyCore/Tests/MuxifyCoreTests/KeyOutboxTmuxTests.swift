import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The lines of the Outbox and the reading of `list-keys`, on a throwaway tmux server.
final class KeyOutboxTmuxTests: DescriptorCheckedTestCase {
    private var directory: URL!
    private var socket: String!
    private var binary: String!
    private var client: ControlClientUnderTest?
    private var outbox = KeyOutbox(token: "test")

    override func setUpWithError() throws {
        binary = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxk-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socket = directory.appendingPathComponent("keys").path
        try tmux("-f", "/dev/null", "new-session", "-d", "-s", "0", "-x", "80", "-y", "24", reader("first"))
        let version = try tmux("display-message", "-p", "#{version}")
        let numbers = version.split { !$0.isNumber }.compactMap { Int($0) }
        if numbers.count >= 2, (numbers[0], numbers[1]) < (3, 4) { throw XCTSkip("send-keys -K came with tmux 3.4") }
    }

    override func tearDownWithError() throws {
        client?.client.stop()
        client = nil
        if let directory {
            if let path = try? tmux("display-message", "-p", "#{socket_path}"), path.hasSuffix("/\(directory.lastPathComponent)/keys") {
                _ = try? tmux("kill-server")
            }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        environment["TMUX_TMPDIR"] = directory.path
        environment["LANG"] = "en_US.UTF-8"
        return environment
    }

    @discardableResult
    private func tmux(_ arguments: String...) throws -> String {
        try CommandRunner().run(CommandInvocation(executable: binary, arguments: ["-u", "-S", socket] + arguments),
                                environment: environment)
            .trimmingCharacters(in: .newlines)
    }

    /// A program that keeps each byte it gets in the file `name`.
    private func reader(_ name: String) -> String {
        let path = directory.appendingPathComponent(name).path
        return "stty raw -echo; : > \(path).ready; exec cat > \(path)"
    }

    private func pane(_ name: String, split: Bool = false) throws -> PaneID {
        let id = split
            ? try tmux("split-window", "-d", "-P", "-F", "#{pane_id}", "-t", "0:0", reader(name))
            : try tmux("display-message", "-p", "-t", "0:0.0", "#{pane_id}")
        let ready = directory.appendingPathComponent("\(name).ready").path
        try eventually("\(name) does not read yet") { FileManager.default.fileExists(atPath: ready) }
        return try XCTUnwrap(PaneID(rawValue: id))
    }

    private func typed(_ name: String) -> String {
        String(decoding: (try? Data(contentsOf: directory.appendingPathComponent(name))) ?? Data(), as: UTF8.self)
    }

    /// Waits until the program of `name` has read all of `text`, and nothing else.
    private func expect(_ name: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try eventually("\(name) did not read all of it", fail: ignoreTheTimeout) { typed(name).utf8.count >= text.utf8.count }
        XCTAssertEqual(Array(typed(name).utf8), Array(text.utf8), "\(name) read \(typed(name).debugDescription)", file: file, line: line)
    }

    private func attach() throws -> ControlClientUnderTest {
        client?.client.stop()
        let attached = try ControlClientUnderTest(binary: binary, arguments: ["-u", "-S", socket, "-C", "attach-session", "-t", "0"],
                                                  environment: environment)
        client = attached
        return attached
    }

    private func put(_ input: PaneInput, for pane: PaneID) -> KeyBatch {
        outbox.put(input, for: pane, at: Date(timeIntervalSinceReferenceDate: 0))[0]
    }

    /// Sends the line of `batch` and returns the Pane's mark after it.
    @discardableResult
    private func send(_ batch: KeyBatch, keyTables: Bool = true) throws -> PaneMark? {
        let replies = try XCTUnwrap(client).run(outbox.line(for: batch, keyTables: keyTables))
        return replies.last.flatMap(PaneMark.init)
    }

    private func panes() throws -> Int { try tmux("list-panes", "-t", "0:0").split(separator: "\n").count }

    private let prefix = TmuxKey(character: "b", modifiers: .control)!
    private func keys(_ characters: String...) -> PaneInput { .keys(characters.map { TmuxKey(character: $0)! }) }

    // MARK: - The guard

    func testTheSameBatchAgainTypesNothing() throws {
        let first = try pane("first")
        _ = try attach()
        let batch = put(keys("a"), for: first)
        XCTAssertEqual(try send(batch)?.number, batch.number)
        XCTAssertEqual(try send(batch)?.number, batch.number)
        try send(put(keys("z"), for: first))
        try expect("first", "az")
    }

    func testAPrefixAndItsKeyInOneBatchRunTheBindingOnce() throws {
        let first = try pane("first")
        try tmux("bind-key", "d", "split-window", "-d", "exec sleep 600")
        _ = try attach()
        let batch = put(.keys([prefix, TmuxKey(character: "d")!]), for: first)
        try send(batch)
        try eventually("the binding did not run") { try panes() == 2 }
        try send(batch)
        try send(put(keys("z"), for: first))
        try expect("first", "z")
        XCTAssertEqual(try panes(), 2)
    }

    func testAKeyWhoseClientDiedAfterThePrefixReachesTheProgram() throws {
        let first = try pane("first")
        try tmux("bind-key", "d", "split-window", "-d", "exec sleep 600")
        _ = try attach()
        try send(put(.keys([prefix]), for: first))
        _ = try attach()
        try send(put(keys("d"), for: first))
        try expect("first", "d")
        XCTAssertEqual(try panes(), 1, "so a prefix and its key are one Batch")
    }

    func testAKeyForAPaneThatIsNotActiveTypesNothingAndTheNumberShowsIt() throws {
        let first = try pane("first")
        let second = try pane("second", split: true)
        let control = try attach()
        _ = try control.run("send-keys -K x")
        try expect("first", "x")

        let batch = put(keys("a"), for: second)
        XCTAssertEqual(try send(batch)?.number, 0)
        try tmux("select-pane", "-t", second.rawValue)
        XCTAssertEqual(try send(batch)?.number, batch.number)
        try expect("first", "x")
        try expect("second", "a")
    }

    func testABatchDoesNotPassOneThatTmuxSkipped() throws {
        let first = try pane("first")
        let second = try pane("second", split: true)
        _ = try attach()
        let skipped = put(keys("a"), for: second)
        let next = put(keys("b"), for: second)
        try send(skipped)
        try tmux("select-pane", "-t", second.rawValue)
        XCTAssertEqual(try send(next)?.number, 0)
        try send(skipped)
        XCTAssertEqual(try send(next)?.number, next.number)
        try expect("second", "ab")
        try expect("first", "")
        XCTAssertNotEqual(first, second)
    }

    func testABindingThatSelectsAnotherPaneActsBeforeTheNextLineIsJudged() throws {
        let first = try pane("first")
        _ = try pane("second", split: true)
        let control = try attach()
        let away = put(.keys([prefix, TmuxKey(character: "o")!]), for: first)
        let late = put(keys("a"), for: first)
        let replies = try control.run(outbox.line(for: away, keyTables: true) + "\n" + outbox.line(for: late, keyTables: true))
        XCTAssertEqual(replies.last.flatMap(PaneMark.init)?.number, away.number)
        try tmux("send-keys", "-t", "0:0.1", "-l", "z")
        try expect("second", "z")
        try expect("first", "")
    }

    func testMouseBytesReachAPaneThatIsNotActive() throws {
        _ = try pane("first")
        let second = try pane("second", split: true)
        _ = try attach()
        let batch = put(.mouse(Data("\u{1b}[<64;1;1M".utf8)), for: second)
        XCTAssertEqual(try send(batch)?.number, batch.number)
        try send(batch)
        try tmux("send-keys", "-t", second.rawValue, "-l", "z")
        try expect("second", "\u{1b}[<64;1;1Mz")
    }

    func testABurnedNumberRefusesTheLateLine() throws {
        let first = try pane("first")
        let control = try attach()
        let late = put(keys("a"), for: first)
        let replies = try control.run(outbox.line(for: KeyOutbox.Burn(pane: first, number: late.number)))
        XCTAssertEqual(replies.last.flatMap(PaneMark.init)?.number, late.number)
        try send(late)
        try send(put(keys("z"), for: first))
        try expect("first", "z")
    }

    func testAGonePaneHasNoMarkAndTheLiveOnesAreListed() throws {
        let first = try pane("first")
        let control = try attach()
        let gone = try XCTUnwrap(PaneID(rawValue: "%999"))
        XCTAssertNil(try send(put(keys("a"), for: gone)))
        XCTAssertNil(try send(put(.mouse(Data([65])), for: gone)))
        try send(put(keys("z"), for: first))
        let marks = PaneMark.panes(try control.run(outbox.marksLine))
        XCTAssertEqual(Array(marks.keys), [first])
        XCTAssertEqual(marks[first]?.number, 3)
        XCTAssertEqual(try control.run(outbox.markLine(first)).last.flatMap(PaneMark.init), marks[first])
    }

    // MARK: - Quoting

    private let texts = [
        "a 'single' \"double\" ; #{pane_id} #[fg=red] $HOME ${HOME} \\ \\n \\; %% %1 ~ ~root { } `x`",
        "-l", "--", ";", "a;", "a\\;", "'", "\"", "~", "~'", "$", "#", "{", "}", "%if 1", "\\",
        "two\nlines\r\tand \u{1b} and \u{7f}", "it's\n$HOME", "é ű 漢 😀 e\u{301}",
        (33...126).map { String(UnicodeScalar(UInt8($0))) }.joined(),
    ]

    func testATextReachesThePaneAsItIs() throws {
        let first = try pane("first")
        _ = try attach()
        var all = ""
        for text in texts + [String(repeating: "'\n$\\", count: KeyOutbox.textBytes / 4)] {
            let batch = put(.text(text), for: first)
            XCTAssertEqual(try send(batch)?.number, batch.number, text.debugDescription)
            all += text
            try expect("first", all)
        }
    }

    func testATextAndNamesReachThePaneWithoutKeyTablesToo() throws {
        let first = try pane("first")
        _ = try attach()
        var all = ""
        for text in texts {
            try send(put(.text(text), for: first), keyTables: false)
            all += text
        }
        try send(put(keys(";", "'", "-", "\\"), for: first), keyTables: false)
        try expect("first", all + ";'-\\")
    }

    func testEachCharacterKeyReachesThePaneByName() throws {
        let first = try pane("first")
        _ = try attach()
        let characters = (32...126).map { String(UnicodeScalar(UInt8($0))) } + ["é", "漢"]
        try send(put(.keys(characters.map { TmuxKey(character: $0)! }), for: first))
        try expect("first", characters.joined())
    }

    // MARK: - list-keys

    private func keyTable() throws -> KeyTable {
        KeyTable(listKeys: try tmux("list-keys"),
                 prefixes: [try tmux("show-options", "-gv", "prefix"), try tmux("show-options", "-gv", "prefix2")])
    }

    func testTmuxWritesEachNameAsTmuxKeyDoes() throws {
        let specials: [TmuxKey.Special] = [.enter, .tab, .backspace, .escape, .up, .down, .left, .right, .home, .end,
                                           .pageUp, .pageDown, .insert, .delete] + (1...12).map { .function($0) }
        let modifiers: [TmuxKey.Modifiers] = [[], .shift, .control, .option, [.control, .option, .shift]]
        var keys = specials.flatMap { special in modifiers.compactMap { TmuxKey(special: special, modifiers: $0) } }
        for character in (32...126).map({ String(UnicodeScalar(UInt8($0))) }) + ["é"] {
            keys += [TmuxKey(character: character)!, TmuxKey(character: character, modifiers: .option)!]
        }
        keys += "abcdefghjklnopqrstuvwxyz".map { TmuxKey(character: String($0), modifiers: .control)! }
        keys.append(TmuxKey(character: " ", modifiers: .control)!)
        // One table per name, so a name that tmux reads as another key cannot hide it.
        let lines = keys.enumerated().map { index, key in
            "bind-key -T names\(index) -- \(KeyOutbox.quote(key.name)) switch-client -T found"
        }
        let script = directory.appendingPathComponent("bind.conf")
        try lines.joined(separator: "\n").write(to: script, atomically: true, encoding: .utf8)
        try tmux("source-file", script.path)
        // With no prefix, which would answer before the binding does.
        let table = KeyTable(listKeys: try tmux("list-keys"), prefixes: [])
        for (index, key) in keys.enumerated() {
            XCTAssertEqual(table.next(after: key, in: "names\(index)"), .waits("found"), key.name)
        }
    }

    func testTheDefaultBindings() throws {
        let table = try keyTable()
        let key = { (character: String) in TmuxKey(character: character)! }
        for character in [":", ",", "$", "&", "'", ".", "/", "<", ">", "=", "C", "D", "f", "q", "s", "w", "x"] {
            XCTAssertNotNil(table.opensTmuxScreen(key(character), table: "prefix"), character)
        }
        for character in ["%", "\"", "c", "d", "n", "o", "z", "[", "]", "{", "}", ";", "#"] {
            XCTAssertNil(table.opensTmuxScreen(key(character), table: "prefix"), character)
        }
        XCTAssertEqual(table.next(after: prefix, in: "root"), .waits("prefix"))
        XCTAssertEqual(table.next(after: TmuxKey(special: .up)!, in: "prefix"), .repeats("prefix"))
        XCTAssertEqual(table.next(after: key("c"), in: "prefix"), .root)
        XCTAssertFalse(table.binds(key("c")))
        XCTAssertFalse(table.binds(TmuxKey(special: .up)!))
    }

    func testTmuxRunsTheCommandThatAScreenBindingGives() throws {
        try tmux("bind-key", "y", "if-shell -F 0 { command-prompt } { set-option -g @a ';' } ; set-option -g @b \"{ $ }\"")
        try tmux("bind-key", "u", "if-shell", "-F", "0", "command-prompt", "set-option -g @c 3")
        let table = try keyTable()
        let control = try attach()
        for character in ["y", "u"] {
            _ = try control.run(try XCTUnwrap(table.opensTmuxScreen(TmuxKey(character: character)!, table: "prefix")))
        }
        XCTAssertEqual(try tmux("show-options", "-gv", "@a"), ";")
        XCTAssertEqual(try tmux("show-options", "-gqv", "@c"), "3")
        XCTAssertNotEqual(try tmux("show-options", "-gqv", "@b"), "")
    }
}

/// A control client that runs one line at a time and gives the lines of its replies.
private final class ControlClientUnderTest {
    private final class Replies: @unchecked Sendable {
        private let lock = NSLock()
        private var parser = ControlModeParser()
        private var replies: [[String]] = []

        func read(_ lines: [String]) {
            lock.lock()
            defer { lock.unlock() }
            for case .reply(_, _, let lines) in parser.feed(Data((lines.joined(separator: "\n") + "\n").utf8)) {
                replies.append(lines.map { String(decoding: $0, as: UTF8.self) })
            }
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            replies = []
        }

        /// The lines of the replies before the one that printed `marker`, once it is there.
        func before(_ marker: String) -> [String]? {
            lock.lock()
            defer { lock.unlock() }
            return replies.firstIndex(of: [marker]).map { replies[..<$0].flatMap { $0 } }
        }
    }

    let client: PipeControlClient
    private let replies = Replies()
    private var runs = 0

    init(binary: String, arguments: [String], environment: [String: String]) throws {
        client = try PipeControlClient(invocation: CommandInvocation(executable: binary, arguments: arguments),
                                       environment: environment, onLines: replies.read, onExit: {})
        _ = try run("display-message -p attached")
    }

    /// Sends `line` and waits for the replies of all of it. Returns their lines, in order.
    func run(_ line: String) throws -> [String] {
        runs += 1
        let marker = "muxify-test-\(runs)"
        replies.clear()
        client.send(line + "\ndisplay-message -p \(marker)")
        try eventually("tmux did not answer") { replies.before(marker) != nil }
        return replies.before(marker) ?? []
    }
}
