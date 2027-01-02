import XCTest
@testable import MuxifyCore

/// The screens are real: `AgentPrompt.arguments(for:)` printed them in tmux while each Agent ran against a stub API.
/// Names that end in `home` have the cursor on the first character of the draft, as an empty prompt has it.
final class AgentPromptTests: XCTestCase {
    private func assertPrompts(_ kind: AgentKind, _ folder: String, _ expected: [String: AgentPrompt]) throws {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: folder, withExtension: nil, subdirectory: "Fixtures/agent-prompts"))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), Set(expected.keys))
        for (name, prompt) in expected {
            let screen = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            XCTAssertEqual(AgentPrompt(screen, of: kind), prompt, name)
        }
    }

    func testClaudeCode() throws {
        try assertPrompts(.claude, "claude-2.1.358", [
            "empty": .empty, "empty-unfocused": .empty, "empty-stashed": .empty, "empty-help": .empty, "empty-named": .empty,
            "empty-short-pane": .empty, "empty-native-cursor": .empty, "vim": .empty, "start-fullscreen": .empty,
            "start-suggestion": .empty, "suggestion": .empty, "suggestion-light-theme": .empty,
            "working": .empty, "queued": .empty, "queued-narrow": .empty, "queued-native-cursor": .empty,
            "one-line": .text("fixthetests"), "one-line-home": .text("fixthetests"), "one-character-home": .text("a"),
            "slash-home-light-theme": .text("/help"), "ultrathink-home": .text("ultrathink"), "multi-line": .text("firstthirdline"),
            "pasted": .text("[Pastedtext#1+39lines]"), "image-home": .text("[Image#1]"), "working-draft": .text("typedwhileworking"),
            "narrow-draft": .text("narrowdraftthatwraps"), "shell-mode": .text("!"), "shell-command": .text("!ls"),
            "spaces": .text(""), "line-break": .text(""), "line-break-home": .text(""),
            "history-search": .unreadable, "tall-draft-short-pane": .unreadable, "tall-draft-fullscreen": .unreadable,
            // With NO_COLOR, the hint looks like typed text.
            "queued-no-color": .text("Pressuptoeditqueuedmessages"),
        ])
    }

    func testCodex() throws {
        try assertPrompts(.codex, "codex-0.180.0", [
            "empty": .empty, "working": .empty, "queued": .empty, "narrow": .empty,
            "one-line": .text("fixthetests"), "one-character-home": .text("a"), "multi-line": .text("firstthirdline"),
            "working-draft": .text("typedwhileworking"), "narrow-draft": .text("narrowdraftthatwrapstwice"),
            "shell-mode": .text("!"), "spaces": .text(""), "tall-draft-home": .text(""), "tall-draft-one-row": .text(""),
        ])
    }

    func testOpenCode() throws {
        try assertPrompts(.opencode, "opencode-1.19.6", [
            "empty": .empty, "after-turn": .empty, "working": .empty, "queued-narrow": .empty,
            "one-line": .text("fixthetests"), "one-line-home": .text("fixthetests"), "pasted": .text("[Pasted~40lines]"),
            "working-draft": .text("typedwhileworking"), "narrow-draft": .text("narrowdraftthatwrapstwice"),
            "shell-mode": .text("Runacommand…\"pwd\""), "shell-mode-after-turn": .text(""), "tall-draft": .text(""),
        ])
    }

    func testPi() throws {
        try assertPrompts(.pi, "pi-1.10.0", [
            "empty": .empty, "working": .empty, "queued-narrow": .empty,
            "one-line": .text("fixthetests"), "one-character-home": .text("a"), "multi-line": .text("firstthirdline"),
            "pasted": .text("[paste#1+40lines]"), "working-draft": .text("typedwhileworking"),
            "narrow-draft": .text("narrowdraftthatwrapstwice"), "tall-draft": .text(""),
        ])
    }

    func testARuleThatTheUserTypedIsNotTheEdgeOfThePromptOfPi() {
        let rule = "\u{1B}[2m" + String(repeating: "─", count: 20) + "\u{1B}[0m"
        XCTAssertEqual(AgentPrompt("0 1\n\(rule)\n\u{1B}[7m \u{1B}[0m\n\(rule)\n", of: .pi), .empty)
        XCTAssertEqual(AgentPrompt("0 2\n\(rule)\n" + String(repeating: "─", count: 20) + "\n\u{1B}[7m \u{1B}[0m\n\(rule)\n", of: .pi), .text(""))
    }

    func testAScreenThatIsNotAPromptIsNeverEmpty() {
        for kind in AgentKind.builtIn + [.named("amp")] {
            for screen in ["", "0 0\n", "0 0\n\n\n", "2 1\n$ ls\nfile\n", "5 90\n❯ \n", "garbage"] {
                XCTAssertEqual(AgentPrompt(screen, of: kind), .unreadable, "\(kind) \(screen.debugDescription)")
            }
        }
    }

    func testAPromptHoldsMoreThanTheMessageOnlyWhenTheScreenProvesIt() {
        let long = String(repeating: "a long message ", count: 20)
        let squeezed = long.filter { $0 != " " }
        for (shown, message, more) in [
            ("yesplease", "yes\nplease", false), ("yespleasebut", "yes please", true), ("butyesplease", "yes please", true), ("yesyes", "yes", true),
            (squeezed, long, false), (String(squeezed.suffix(100)), long, false), (String(squeezed.suffix(100)) + "x", long, true),
            ("[Pastedtext#1+39lines]", long, false), ("[Pastedtext#1+39lines]x", long, true), ("x[paste#1+39lines]", long, true),
            ("[Image#1]", "/tmp/a.png", false), ("", "yes", false),
        ] {
            XCTAssertEqual(AgentPrompt.text(shown).holdsMore(than: message), more, "\(shown) after \(message)")
        }
        XCTAssertFalse(AgentPrompt.empty.holdsMore(than: "yes"))
        XCTAssertFalse(AgentPrompt.unreadable.holdsMore(than: "yes"))
    }
}
