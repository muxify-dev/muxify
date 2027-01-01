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
        XCTAssertEqual(table.next(after: key("a", .control), in: "prefix"), .start)
        XCTAssertEqual(table.next(after: key("g"), in: "prefix"), .waits("move"))
        XCTAssertEqual(table.next(after: key("x"), in: "other"), .start, "any key of this table goes back")
    }

    func testARepeatingKeyStaysInItsTable() {
        XCTAssertEqual(table.next(after: key("H"), in: "prefix"), .repeats("prefix"))
        XCTAssertEqual(table.next(after: key("r"), in: "prefix"), .start)
        XCTAssertEqual(table.next(after: key("k"), in: "root"), .start)
    }

    func testAKeyIsBoundWhenItIsThePrefixOrInTheRootTable() {
        XCTAssertTrue(table.binds(key("a", .control)))
        XCTAssertTrue(table.binds(key("'", .option)))
        XCTAssertFalse(table.binds(key("r")))
    }

    func testKeysStartInTheTableOfTheKeyTableOption() {
        let table = KeyTable(listKeys: """
        bind-key -T root   Escape display-message root
        bind-key -T root   x      display-message root
        bind-key -T labels Escape run-shell close
        bind-key -T labels r      switch-client -T root
        bind-key -T labels l      switch-client -T labels
        bind-key -T any    Any    run-shell noop
        """, prefixes: ["C-b"], start: "labels")
        XCTAssertTrue(table.binds(TmuxKey(special: .escape)!))
        XCTAssertFalse(table.binds(key("x")), "the root table is not in use")
        XCTAssertTrue(table.binds(key("b", .control)), "the prefix works in every table")
        XCTAssertFalse(table.bindsAnyKey)
        XCTAssertEqual(table.next(after: key("r"), in: table.start), .waits("root"), "one key of the root table")
        XCTAssertEqual(table.next(after: key("l"), in: table.start), .start)
        XCTAssertTrue(KeyTable(listKeys: "bind-key -T any Any run-shell noop", prefixes: [], start: "any").bindsAnyKey)
        XCTAssertEqual(KeyTable(listKeys: "", prefixes: [], start: "").start, "root", "tmux reads an empty option as root")
    }
}
