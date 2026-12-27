import XCTest
import PaneCore
@testable import TmuxPanes

final class SurfaceReportTests: XCTestCase {
    private func inputs(_ text: String) -> [PaneInput] {
        var report = SurfaceReport()
        return report.inputs(Data(text.utf8))
    }

    private func keys(_ names: String...) -> PaneInput {
        .keys(names.map { name in
            var modifiers: TmuxKey.Modifiers = []
            var base = Substring(name)
            if base.hasPrefix("C-") { modifiers.insert(.control); base = base.dropFirst(2) }
            if base.hasPrefix("M-") { modifiers.insert(.option); base = base.dropFirst(2) }
            let special: [Substring: TmuxKey.Special] = ["Enter": .enter, "Up": .up, "Escape": .escape, "PPage": .pageUp]
            return special[base].flatMap { TmuxKey(special: $0, modifiers: modifiers) }
                ?? TmuxKey(character: String(base), modifiers: modifiers)!
        })
    }

    func testAnAnswerToAProgramsQuestionIsNoInput() {
        for answer in ["\u{1b}[1;1R", "\u{1b}[0n", "\u{1b}[?62;22c", "\u{1b}[>1;10;0c", "\u{1b}[?2004;1$y", "\u{1b}[?0u",
                       "\u{1b}[8;24;80t", "\u{1b}]11;rgb:0000/0000/0000\u{7}", "\u{1b}]10;rgb:ffff/ffff/ffff\u{1b}\\",
                       "\u{1b}P>|ghostty 1.2\u{1b}\\", "\u{1b}_Gi=1;OK\u{1b}\\", "\u{1b}[I", "\u{1b}[O"] {
            XCTAssertEqual(inputs(answer), [], answer.debugDescription)
        }
    }

    func testMouseReportsStayBytesAlsoBesideAnAnswer() {
        for mouse in ["\u{1b}[<0;1;1M", "\u{1b}[<0;1;1m", "\u{1b}[M !!", "\u{1b}[32;5;6M"] {
            XCTAssertEqual(inputs(mouse), [.mouse(Data(mouse.utf8))], mouse.debugDescription)
        }
        XCTAssertEqual(inputs("\u{1b}[1;1R\u{1b}[<0;2;3M\u{1b}[<0;2;3m"), [.mouse(Data("\u{1b}[<0;2;3M\u{1b}[<0;2;3m".utf8))])
    }

    func testABracketedPasteKeepsItsMarks() {
        let paste = "\u{1b}[200~one\rtwo\u{1b}[201~"
        XCTAssertEqual(inputs(paste), [.paste(paste)])
    }

    func testAPasteThatASurfaceWritesInPartsIsOneText() {
        var report = SurfaceReport()
        XCTAssertEqual(report.inputs(Data("\u{1b}[200~".utf8)), [])
        XCTAssertEqual(report.inputs(Data("ls\n".utf8)), [])
        XCTAssertEqual(report.inputs(Data("\u{1b}[201~x".utf8)), [.paste("\u{1b}[200~ls\n\u{1b}[201~"), .paste("x")])
    }

    func testWhatAGhosttyBindingWritesGoesAsKeysSoThatTmuxBindingsRun() {
        XCTAssertEqual(inputs("\u{2}c"), [keys("C-b", "c")])
        XCTAssertEqual(inputs("\u{1b}x\r"), [keys("M-x", "Enter")])
        XCTAssertEqual(inputs("\u{1b}OA"), [keys("Up")])
        XCTAssertEqual(inputs("\u{1b}[5~"), [keys("PPage")])
        XCTAssertEqual(inputs("\u{1b}"), [keys("Escape")])
    }

    func testAPasteWithoutMarksIsText() {
        XCTAssertEqual(inputs("echo one\rtwo"), [.paste("echo one\rtwo")])
        XCTAssertEqual(inputs("plain words"), [.paste("plain words")])
    }
}
