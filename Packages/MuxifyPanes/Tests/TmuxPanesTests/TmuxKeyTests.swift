import XCTest
import PaneCore
@testable import TmuxPanes

final class TmuxKeyTests: XCTestCase {
    private func name(_ character: String, _ modifiers: TmuxKey.Modifiers = []) -> String? {
        TmuxKey(character: character, modifiers: modifiers)?.name
    }

    private func name(_ special: TmuxKey.Special, _ modifiers: TmuxKey.Modifiers = []) -> String? {
        TmuxKey(special: special, modifiers: modifiers)?.name
    }

    func testTheTypedCharacterIsTheNameSoShiftIsNotPartOfIt() {
        XCTAssertEqual(name("%", .shift), "%")
        XCTAssertEqual(name("A", .shift), "A")
        XCTAssertEqual(name("é"), "é")
        XCTAssertEqual(name(" "), "Space")
    }

    func testControlAndOptionGoInFrontInTmuxsOrder() {
        XCTAssertEqual(name("b", .control), "C-b")
        XCTAssertEqual(name("B", [.control, .shift]), "C-b")
        XCTAssertEqual(name("f", [.option, .control]), "C-M-f")
        XCTAssertEqual(name(" ", .control), "C-Space")
        XCTAssertEqual(name("F", [.option, .shift]), "M-F")
    }

    func testASpecialKeyKeepsShift() {
        XCTAssertEqual(name(.left, .option), "M-Left")
        XCTAssertEqual(name(.function(5), .shift), "S-F5")
        XCTAssertEqual(name(.up, [.shift, .control, .option]), "C-M-S-Up")
        XCTAssertEqual(name(.tab, .shift), "BTab")
        XCTAssertEqual(name(.pageUp), "PPage")
        XCTAssertEqual(name(.delete), "DC")
    }

    func testWhatTmuxHasNoNameForIsNil() {
        XCTAssertNil(name("k", .command))
        XCTAssertNil(name(.enter, .command))
        XCTAssertNil(name("\u{2}", .control), "a control character")
        XCTAssertNil(name("\n"))
        XCTAssertNil(name("\u{F700}"), "macOS's character for the Up arrow")
        XCTAssertNil(name("ab"), "more than one character is text")
        XCTAssertNil(name(""))
        XCTAssertNil(name(.function(13)))
    }
}
