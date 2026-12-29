import Foundation
import PaneCore
import XCTest
@testable import TmuxPanes

/// tmux takes `ESC k <title> ESC \` from a program and shows nothing of it. A control client gets it raw.
final class ProgramTitleTests: XCTestCase {
    private let pane = PaneID(rawValue: "%0")!

    func testATitleShowsNothingWhereverTheOutputCutsIt() {
        let whole = Array("a\u{1b}kМ gb;\u{7}\r\n\u{1b}\\RESULT\r\n\u{1b}[31mred\u{1b}[0m k \u{1b}(B".utf8)
        let shown = "a\u{1b}\u{1b}\\RESULT\r\n\u{1b}[31mred\u{1b}[0m k \u{1b}(B"
        for cut in 0...whole.count {
            for end in cut...whole.count {
                XCTAssertEqual(output([whole[..<cut], whole[cut..<end], whole[end...]].map { Data($0) }), shown, "cut at \(cut) and \(end)")
            }
        }
    }

    func testATitleEndsWhereTmuxEndsIt() {
        XCTAssertEqual(output([Data("\u{1b}kone\u{1b}ktwo\u{1b}[1mbold".utf8)]), "\u{1b}\u{1b}\u{1b}[1mbold")
        XCTAssertEqual(output([Data("\u{1b}kone\u{18}text".utf8)]), "\u{1b}\u{18}text")
        XCTAssertEqual(output([Data("\u{1b}kone\u{1a}text".utf8)]), "\u{1b}\u{1a}text")
    }

    func testATitleThatTheScreenCutsGoesOnInTheOutput() {
        var machine = TmuxPaneMachine()
        XCTAssertEqual(show(in: &machine, pending: "\\033kg").suffix(1), "\u{1b}")
        XCTAssertEqual(text(machine.handle(.output(pane, Data("b\u{1b}\\RESULT".utf8)))), "\u{1b}\\RESULT")
    }

    /// The screen has all that came before it, so a title that the lost output began does not hide what follows.
    func testAScreenEndsATitleThatItDoesNotHave() {
        var machine = TmuxPaneMachine()
        _ = show(in: &machine)
        _ = machine.handle(.output(pane, Data("\u{1b}kgb".utf8)))
        guard case .capture(let read)? = machine.handle(.paused(pane)).last else { return XCTFail("no read") }
        _ = machine.handle(.reply(read, replies()))
        XCTAssertEqual(text(machine.handle(.output(pane, Data("RESULT".utf8)))), "RESULT")
    }

    private func output(_ parts: [Data]) -> String {
        var machine = TmuxPaneMachine()
        _ = show(in: &machine)
        return parts.map { text(machine.handle(.output(pane, $0))) }.joined()
    }

    private func show(in machine: inout TmuxPaneMachine, pending: String = "") -> String {
        let actions = machine.handle(.layout(WindowLayout("a87d,100x30,0,0,0")!, zoomed: false, active: pane))
        guard case .capture(let read)? = actions.last else { XCTFail("no read: \(actions)"); return "" }
        return text(machine.handle(.reply(read, replies(pending: pending))))
    }

    private func replies(pending: String = "") -> [ScreenRead.Reply] {
        ["", "history_size=0", "", "", "", pending].map { (true, [Data($0.utf8)]) }
    }

    private func text(_ actions: [TmuxPaneMachine.Action]) -> String {
        String(decoding: actions.reduce(into: Data()) { bytes, action in
            switch action {
            case .screen(_, let data), .output(_, let data): bytes += data
            default: break
            }
        }, as: UTF8.self)
    }
}
