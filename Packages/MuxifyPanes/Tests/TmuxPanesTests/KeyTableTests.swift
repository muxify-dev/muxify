import XCTest
import PaneCore
@testable import TmuxPanes

final class KeyTableTests: XCTestCase {
    private func key(_ character: String, _ modifiers: TmuxKey.Modifiers = []) -> TmuxKey {
        TmuxKey(character: character, modifiers: modifiers)!
    }

    private let table = KeyTable(listKeys: #"""
    bind-key    -T prefix       \;                        last-pane
    bind-key    -T prefix       \"                        split-window
    bind-key    -T prefix       r                         command-prompt -I "#W" { rename-window "%%" }
    bind-key    -T prefix       g                         switch-client -T move
    bind-key -r -T prefix       H                         resize-pane -L
    bind-key    -T prefix       i                         if-shell -F 1 "display-popup 'echo a'" "display-message no"
    bind-key    -T prefix       m                         if-shell -F "#{?x}" { display-message a } { if-shell -b true { menu a b c } }
    bind-key    -T prefix       n                         display-message "a;command-prompt" \; display-message '{ choose-tree }'
    bind-key    -T prefix       o                         display-message a \; choose-tree -Zs
    bind-key    -T prefix       p                         run-shell "tmux command-prompt"
    bind-key    -T prefix       q                         run-shell -C "display-menu -T x y z {new-window}"
    bind-key    -T prefix       t                         if-shell -F "#{command-prompt}" { display-message a }
    bind-key    -T root         "M-'"                     display-message x
    bind-key    -T root         C-\\                      confirm-before -p "a \"b\"?" kill-pane
    bind-key    -T move         x                         display-message x
    bind-key    -T move         y                         if-shell -F 0 { display-message \; choose-tree } { display-message a ; display-message b }
    bind-key    -T other        Any                       switch-client -T root
    """#, prefixes: ["C-a", "None"])

    private func command(_ character: String, _ table: String = "prefix") -> String? {
        self.table.opensTmuxScreen(key(character), table: table)
    }

    func testABindingThatOpensAScreenGivesItsWholeCommand() {
        XCTAssertEqual(command("r"), ##"command-prompt -I "#W" { rename-window "%%" }"##)
        XCTAssertEqual(command("o"), "display-message a ; choose-tree -Zs", "a `\\;` of bind-key is `;` outside it")
        XCTAssertEqual(table.opensTmuxScreen(key("\\", .control), table: "root"), #"confirm-before -p "a \"b\"?" kill-pane"#)
    }

    func testAScreenInsideIfShellOrABlockOrRunShellCIsSeen() {
        for character in ["i", "m", "q"] {
            XCTAssertNotNil(command(character), character)
        }
    }

    func testQuotedTextAConditionAndAScriptAreNotCommands() {
        for character in ["n", "p", "t", "g", ";", "\"", "H", "z"] {
            XCTAssertNil(command(character), character)
        }
    }

    func testInsideABlockAnEscapedSemicolonIsAnArgument() {
        XCTAssertNil(command("y", "move"))
    }

    func testAPrefixOrATableSwitchWaitsForTheNextKey() {
        XCTAssertEqual(table.next(after: key("a", .control), in: "root"), .waits("prefix"))
        XCTAssertEqual(table.next(after: key("a", .control), in: "move"), .waits("prefix"), "the prefix works in other tables")
        XCTAssertEqual(table.next(after: key("a", .control), in: "prefix"), .root)
        XCTAssertEqual(table.next(after: key("g"), in: "prefix"), .waits("move"))
        XCTAssertEqual(table.next(after: key("x"), in: "other"), .root, "any key of this table goes back")
    }

    func testARepeatingKeyStaysInItsTable() {
        XCTAssertEqual(table.next(after: key("H"), in: "prefix"), .repeats("prefix"))
        XCTAssertEqual(table.next(after: key("r"), in: "prefix"), .root)
        XCTAssertEqual(table.next(after: key("k"), in: "root"), .root)
    }

    func testAKeyIsBoundWhenItIsThePrefixOrInTheRootTable() {
        XCTAssertTrue(table.binds(key("a", .control)))
        XCTAssertTrue(table.binds(key("'", .option)))
        XCTAssertFalse(table.binds(key("r")))
    }
}
