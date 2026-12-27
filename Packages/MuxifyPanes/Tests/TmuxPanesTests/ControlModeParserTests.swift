import XCTest
import PaneCore
@testable import TmuxPanes

/// Muxify Mobile reads the same control protocol; its cases and its recorded data are here too, so both apps agree.
final class ControlModeParserTests: XCTestCase {
    func testTheRecordedSessionGivesTheSameMessagesHoweverTheBytesAreCut() throws {
        for name in ["control-session.txt", "control-all-bytes.txt"] {
            let data = try fixture(name)
            let whole = parse(data)
            var parser = ControlModeParser()
            XCTAssertEqual(data.flatMap { parser.feed(Data([$0])) }, whole, "\(name), a byte at a time")
            for cut in 0...data.count {
                var parser = ControlModeParser()
                XCTAssertEqual(parser.feed(data.prefix(cut)) + parser.feed(data.dropFirst(cut)), whole, "\(name) cut at \(cut)")
            }
        }
    }

    func testEachCommandOfTheRecordedSessionGetsItsOwnReply() throws {
        let replies = replies(in: parse(try fixture("control-session.txt")))
        // The first block, 352, is the attach's own, which answers no command.
        XCTAssertEqual(replies.map(\.number), [357, 358, 359, 360, 361, 362, 367, 369, 371, 372, 376, 382, 387, 392, 398])
        XCTAssertEqual(replies[0].lines, ["probe"])
        XCTAssertEqual(replies[1].lines, ["b25d,80x24,0,0,0"])
        XCTAssertFalse(replies[2].ok)
        XCTAssertEqual(replies[2].lines, ["parse error: unknown command: this-is-not-a-command"])
        // A capture of a zsh prompt has lines that start with `%`.
        let capture = try XCTUnwrap(replies.first { $0.number == 371 })
        XCTAssertTrue(capture.ok)
        XCTAssertEqual(capture.lines.count, 12)
        XCTAssertTrue(capture.lines.contains { $0.contains("echo hello") })
    }

    func testTheRecordedSessionGivesOutputLayoutsAndItsEnd() throws {
        let messages = parse(try fixture("control-session.txt"))
        let outputs: [(PaneID, Data)] = messages.compactMap { if case .output(let pane, let data) = $0 { (pane, data) } else { nil } }
        XCTAssertGreaterThan(outputs.count, 5)
        XCTAssertEqual(outputs[0].0, pane("%0"))
        XCTAssertEqual(outputs[0].1, Data("e\u{8}echo hello\u{1b}[?2004l\r\r\n".utf8))
        XCTAssertEqual(Set(outputs.map(\.0)), [pane("%0"), pane("%1"), pane("%2"), pane("%3")])
        XCTAssertTrue(messages.contains(.layout(window("@0"), visible: "4196,80x24,0,0[80x12,0,0,0,80x11,0,13,2]", zoomed: false)))
        XCTAssertTrue(messages.contains(.other(Data("%window-renamed @1 tmux".utf8))))
        XCTAssertEqual(messages.last, .exit(reason: nil))
    }

    func testEveryByteThatAPaneWritesComesOutAsItWas() throws {
        var payload = Data()
        for case .output(_, let data) in parse(try fixture("control-all-bytes.txt")) { payload.append(data) }
        XCTAssertEqual(Set(payload), Set(0...255))
        // tmux escapes the bytes below a space and the backslash, and nothing else.
        let all = Array(UInt8.min...UInt8.max)
        let escaped = all.flatMap { byte in
            byte < 0x20 || byte == 0x5c ? Array(("\\" + String(repeating: "0", count: 3 - String(byte, radix: 8).count)
                + String(byte, radix: 8)).utf8) : [byte]
        }
        XCTAssertEqual(parse(Data("%output %7 ".utf8) + escaped + Data("\n".utf8)), [.output(pane("%7"), Data(all))])
    }

    func testABackslashThatIsNotAnEscapeStays() {
        XCTAssertEqual(parse(#"%output %0 a\b \9 \01"#), [.output(pane("%0"), Data(#"a\b \9 \01"#.utf8))])
    }

    func testAPausedPaneAndItsExtendedOutput() {
        XCTAssertEqual(parse("%pause %2\n%extended-output %2 12 : a : b\\012\n%continue %2"),
                       [.paused(pane("%2")), .output(pane("%2"), Data("a : b\n".utf8)), .continued(pane("%2"))])
    }

    func testALineThatItCannotReadIsKept() {
        XCTAssertEqual(parse("%something-new $0 whatever\n%window-renamed\n\ntmux: not found\n%output %0 hi"),
                       [.other(Data("%something-new $0 whatever".utf8)), .other(Data("%window-renamed".utf8)),
                        .other(Data("tmux: not found".utf8)), .output(pane("%0"), Data("hi".utf8))])
    }

    func testAnUnfinishedLineOrBlockWaitsForItsEnd() {
        var parser = ControlModeParser()
        XCTAssertEqual(parser.feed(Data("%output %0 he".utf8)), [])
        XCTAssertEqual(parser.feed(Data("llo\n".utf8)), [.output(pane("%0"), Data("hello".utf8))])
        XCTAssertEqual(parser.feed(Data("%begin 1 7 1\nfirst\n".utf8)), [])
        XCTAssertEqual(parser.feed(Data("second\n%end 1 7 1\n".utf8)),
                       [.reply(number: 7, ok: true, lines: [Data("first".utf8), Data("second".utf8)])])
    }

    func testAnEndOfAnotherBlockIsALineOfTheReply() {
        XCTAssertEqual(parse("%begin 1 7 1\n%end 1 8 1\nreal\n%end 1 7 1"),
                       [.reply(number: 7, ok: true, lines: [Data("%end 1 8 1".utf8), Data("real".utf8)])])
    }

    /// A Pane can print such a line, and `capture-pane` then gives it inside the block.
    func testOnlyTheEndWithTheTimeTheNumberAndTheFlagsOfItsBeginClosesABlock() {
        let forged = ["%end 0 7 1", "%error 2 7 1", "%end 1 7 0", "%end 1 7", "%exit"]
        XCTAssertEqual(parse((["%begin 1 7 1"] + forged + ["%end 1 7 1"]).joined(separator: "\n")),
                       [.reply(number: 7, ok: true, lines: forged.map { Data($0.utf8) })])
    }

    func testABlockThatTmuxWroteByItselfIsNoReply() {
        // A hook's block, and a refused attach, whose words say why the client ends.
        XCTAssertEqual(parse("%begin 1 7 0\nhook\n%end 1 7 0\n%begin 1 8 1\nx\n%end 1 8 1\n%begin 1 9\n%end 1 9\n"
                             + "%begin 1 10 0\ncan't find session: @9\n%error 1 10 0"),
                       [.reply(number: 8, ok: true, lines: [Data("x".utf8)]), .reply(number: 9, ok: true, lines: []),
                        .other(Data("can't find session: @9".utf8))])
    }

    func testACarriageReturnBeforeTheNewlineIsNoPartOfTheLine() {
        XCTAssertEqual(parse("%window-pane-changed @2 %9\r\n%exit server exited\r"),
                       [.activePane(window("@2"), pane("%9")), .exit(reason: "server exited")])
    }

    func testAZoomedWindowSaysSo() {
        XCTAssertEqual(parse("%layout-change @0 aaaa,80x24,0,0{40x24,0,0,0,39x24,41,0,1} bbbb,80x24,0,0,1 *Z"),
                       [.layout(window("@0"), visible: "bbbb,80x24,0,0,1", zoomed: true)])
    }

    func testRecordsIncludeTheAttachBeforeTheCommandReplies() throws {
        let data = try fixture("control-session.txt")
        var parser = ControlModeParser()
        let records = parser.feedRecords(data)
        XCTAssertEqual(records.first, .reply(number: 352, ok: true, mine: false, lines: []))
        let commands = records.compactMap { record -> Int? in
            guard case .reply(let number, _, true, _) = record else { return nil }
            return number
        }
        XCTAssertEqual(commands, replies(in: parse(data)).map(\.number))
        var split = ControlModeParser()
        XCTAssertEqual(data.flatMap { split.feedRecords(Data([$0])) }, records)
    }

    func testRecordsKeepARefusedAttachAndBothLayouts() {
        var parser = ControlModeParser()
        let input = "%begin 1 7 0\nrefused\n%error 1 7 0\n%layout-change @0 full visible *Z\n%layout-change @1 old\n"
        XCTAssertEqual(parser.feedRecords(Data(input.utf8)), [
            .reply(number: 7, ok: false, mine: false, lines: [Data("refused".utf8)]),
            .layout(window("@0"), full: "full", visible: "visible", flags: "*Z"),
            .layout(window("@1"), full: "old", visible: "old", flags: "")
        ])
    }

    func testNoticesKeepNamesAndDistinguishLinkedWindows() {
        func notice(_ line: String) -> ControlNotice? { ControlNotice(Data(line.utf8)) }
        XCTAssertEqual(notice("tmux unavailable"), .text("tmux unavailable"))
        XCTAssertEqual(notice("%sessions-changed"), .sessionsChanged)
        XCTAssertEqual(notice("%session-changed $1 work"), .sessionChanged(session: "$1", name: "work"))
        XCTAssertEqual(notice("%session-renamed $0 café  work"), .sessionRenamed(session: "$0", name: "café  work"))
        XCTAssertEqual(notice("%session-window-changed $1 @2"), .sessionWindowChanged(session: "$1", window: window("@2")))
        XCTAssertEqual(notice("%window-add @3"), .windowAdded(window("@3"), linked: true))
        XCTAssertEqual(notice("%unlinked-window-close @3"), .windowClosed(window("@3"), linked: false))
        XCTAssertEqual(notice("%unlinked-window-renamed @1 two words"),
                       .windowRenamed(window("@1"), linked: false, name: "two words"))
        XCTAssertEqual(notice("%pane-mode-changed %1"), .paneModeChanged(pane("%1")))
        XCTAssertEqual(notice("%client-detached other"), .clientDetached("other"))
        XCTAssertEqual(notice("%client-session-changed other $1 two words"),
                       .clientSessionChanged(client: "other", session: "$1", name: "two words"))
        for line in ["%new", "%session-renamed $", "%session-renamed $0 ", "%window-renamed", "%window-add %1"] {
            XCTAssertNil(notice(line))
        }
    }

    private func pane(_ id: String) -> PaneID { PaneID(rawValue: id)! }
    private func window(_ id: String) -> WindowID { WindowID(rawValue: id)! }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/ControlMode")))
    }

    private func parse(_ data: Data) -> [ControlMessage] {
        var parser = ControlModeParser()
        return parser.feed(data)
    }

    /// The messages of `text` and its last line's end.
    private func parse(_ text: String) -> [ControlMessage] { parse(Data((text + "\n").utf8)) }

    private func replies(in messages: [ControlMessage]) -> [(number: Int, ok: Bool, lines: [String])] {
        messages.compactMap {
            guard case .reply(let number, let ok, let lines) = $0 else { return nil }
            return (number, ok, lines.map { String(decoding: $0, as: UTF8.self) })
        }
    }
}
