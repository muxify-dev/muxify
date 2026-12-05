import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// The Approval card drawn in a hosted window, pressed as the user presses it: the answer that its buttons and its
/// field give, and the hook's decision that Claude Code then reads.
@MainActor
final class ApprovalCardViewTests: XCTestCase {
    @Observable final class Answers {
        var text = ""
        var picks: [ApprovalCard.Pick] = []
    }

    private var hosted: HostedWindow?

    override func tearDown() {
        hosted?.close()
        hosted = nil
    }

    /// A Bash PermissionRequest of Claude Code with the suggestion of a rule, as the hook gets it.
    private static let payload = try! JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"session_id": "s", "transcript_path": "/tmp/t.jsonl", "cwd": "/work/app", "hook_event_name": "PermissionRequest",
     "tool_name": "Bash", "tool_input": {"command": "rm -rf build/cache", "description": "Clean the cache"},
     "permission_suggestions": [{"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "rm -rf build/cache"}],
                                 "behavior": "allow", "destination": "localSettings"}]}
    """#.utf8))

    /// Draws the card of the payload's Approval, and returns where it puts its answers.
    private func card() throws -> Answers {
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "a", payload: Self.payload, entries: []))
        let answers = Answers()
        hosted = HostedWindow(Card(approval: approval, answers: answers), size: NSSize(width: 520, height: 320))
        return answers
    }

    private struct Card: View {
        let approval: Approval
        @Bindable var answers: Answers
        var body: some View {
            ApprovalCard(approval: approval, answering: false, failure: nil, planHeight: 200, text: $answers.text) {
                answers.picks.append($0)
            }
        }
    }

    /// The hook's output for the card's one answer.
    private func decision(_ answers: Answers, file: StaticString = #filePath, line: UInt = #line) throws -> String? {
        XCTAssertEqual(answers.picks.count, 1, "the card did not answer once", file: file, line: line)
        guard case .option(let option, let text) = try XCTUnwrap(answers.picks.first, file: file, line: line) else {
            XCTFail("the card answered with no option", file: file, line: line)
            return nil
        }
        guard case .decide(let output) = ClaudeApprovals.decision(
            for: ApprovalAnswer(request: nil, approval: "a", option: option.id, text: text), payload: Self.payload) else { return nil }
        return output
    }

    func testAlwaysAllowTakesASecondTapAndSendsTheSuggestedRule() throws {
        let answers = try card()
        let hosted = try XCTUnwrap(hosted)
        XCTAssertTrue(hosted.press("approval-option-always"))
        hosted.layout()
        XCTAssertNotNil(hosted.element("approval-confirm-always"), "\"Always allow…\" did not ask for a second tap")
        XCTAssertEqual(answers.picks.count, 0, "one tap on \"Always allow…\" answered")
        XCTAssertTrue(hosted.press("approval-confirm-always"))
        let output = try XCTUnwrap(try decision(answers))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
        XCTAssertEqual(decoded, try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": {"behavior": "allow", "updatedPermissions": [
          {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "rm -rf build/cache"}], "behavior": "allow",
           "destination": "localSettings"}]}}}
        """#.utf8)))
    }

    func testDenyOpensAFieldAndSendsItsText() throws {
        let answers = try card()
        let hosted = try XCTUnwrap(hosted)
        XCTAssertTrue(hosted.press("approval-option-deny"))
        hosted.layout()
        let field = try XCTUnwrap(hosted.views(NSTextField.self).first { $0.cell?.accessibilityIdentifier() == "approval-text" },
                                  "\"Deny…\" did not open the text field in the card")
        XCTAssertEqual(answers.picks.count, 0, "\"Deny…\" answered before Send")
        // Typed as the user types: into the field's editor, which tells the card's binding.
        XCTAssertTrue(hosted.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let text = #"Not in this folder, "please""#
        editor.insertText(text, replacementRange: editor.selectedRange())
        hosted.layout()
        XCTAssertEqual(answers.text, text, "the field did not give the card its text")
        XCTAssertTrue(hosted.press("approval-text-send"))
        XCTAssertEqual(try decision(answers), #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"#
                       + #""Not in this folder, \"please\""}}}"#)
    }
}
