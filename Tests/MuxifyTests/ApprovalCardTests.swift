import MuxifyCore
import XCTest
@testable import Muxify

final class ApprovalCardTests: XCTestCase {
    private func question(_ id: String, multi: Bool, other: Bool = true) -> Approval.Question {
        Approval.Question(id: id, text: "Question \(id)?", options: ["0", "1", "2"].map { Approval.Option(id: $0, label: "Label \($0)") },
                          multi: multi, other: other)
    }

    func testOneQuestionThatTakesOneLabelAnswersAtTheTap() {
        var picks = QuestionPicks(questions: [question("0", multi: false)])
        XCTAssertFalse(picks.waitsForSend)
        XCTAssertEqual(picks.tap("2", of: question("0", multi: false)), QuestionPicks.Answer(picks: ["0": ["2"]], other: [:]))
    }

    // MARK: Other

    func testOtherOnOneQuestionWaitsForAWordedAnswerAndALabelStillAnswersAtTheTap() {
        let one = question("0", multi: false)
        var picks = QuestionPicks(questions: [one])
        picks.toggleOther(of: one)
        XCTAssertTrue(picks.isWriting("0"))
        XCTAssertTrue(picks.waitsForSend, "an open Other field did not wait for Send")
        XCTAssertFalse(picks.complete, "Send was on with no text")
        picks.type(" \n", of: "0")
        XCTAssertFalse(picks.complete, "Send was on with a blank text")
        picks.type(" Purple, dark ", of: "0")
        XCTAssertTrue(picks.complete)
        XCTAssertEqual(picks.answer, QuestionPicks.Answer(picks: [:], other: ["0": "Purple, dark"]))
        XCTAssertEqual(picks.tap("1", of: one), QuestionPicks.Answer(picks: ["0": ["1"]], other: [:]),
                       "a label did not answer at the tap, without the text")
        XCTAssertFalse(picks.isWriting("0"), "a label kept the Other field of a question that takes one answer")
    }

    func testOtherTakesThePlaceOfThePickOfAQuestionThatTakesOneAnswer() {
        let one = question("0", multi: false), many = question("1", multi: true)
        var picks = QuestionPicks(questions: [one, many])
        XCTAssertNil(picks.tap("2", of: one))
        picks.toggleOther(of: one)
        XCTAssertEqual(picks.picked["0"] ?? [], [], "Other kept the pick of a question that takes one answer")
        picks.type("Purple", of: "0")
        XCTAssertNil(picks.tap("0", of: many))
        picks.toggleOther(of: many)
        picks.type("Kiwi, gold", of: "1")
        XCTAssertTrue(picks.complete)
        XCTAssertEqual(picks.answer, QuestionPicks.Answer(picks: ["1": ["0"]], other: ["0": "Purple", "1": "Kiwi, gold"]),
                       "a question that takes more lost its pick or its text")
        picks.toggleOther(of: many)
        XCTAssertFalse(picks.isWriting("1"))
        XCTAssertEqual(picks.answer.other, ["0": "Purple"], "a closed Other field kept its text")
        XCTAssertNil(picks.tap("1", of: one))
        XCTAssertFalse(picks.isWriting("0"), "a label kept the Other field of a question that takes one answer")
    }

    func testAQuestionWithoutOtherOpensNoField() {
        let closed = question("0", multi: true, other: false)
        var picks = QuestionPicks(questions: [closed])
        picks.toggleOther(of: closed)
        XCTAssertFalse(picks.isWriting("0"), "a question that takes no typed answer opened a field")
    }

    func testSeveralQuestionsWaitForALabelEachBeforeSendIsOn() {
        let one = question("0", multi: false), many = question("1", multi: true)
        var picks = QuestionPicks(questions: [one, many])
        XCTAssertTrue(picks.waitsForSend)
        XCTAssertFalse(picks.complete, "Send was on with no label")
        XCTAssertNil(picks.tap("0", of: one), "a tap answered before Send")
        XCTAssertNil(picks.tap("2", of: one))
        XCTAssertEqual(picks.picked["0"], ["2"], "a question that takes one label kept two")
        XCTAssertFalse(picks.complete, "Send was on while a question had no label")
        XCTAssertNil(picks.tap("2", of: many))
        XCTAssertNil(picks.tap("0", of: many))
        XCTAssertTrue(picks.complete)
        XCTAssertEqual(picks.picked, ["0": ["2"], "1": ["2", "0"]])
        XCTAssertTrue(picks.isPicked("0", of: "1"))
        XCTAssertFalse(picks.isPicked("0", of: "0"))

        XCTAssertNil(picks.tap("2", of: many))
        XCTAssertNil(picks.tap("0", of: many))
        XCTAssertEqual(picks.picked["1"], [], "a second tap did not take the label back")
        XCTAssertFalse(picks.complete, "Send was on after the last label of a question went")
    }

    func testOneQuestionThatTakesMoreLabelsWaitsForSend() {
        var picks = QuestionPicks(questions: [question("0", multi: true)])
        XCTAssertTrue(picks.waitsForSend)
        XCTAssertNil(picks.tap("1", of: question("0", multi: true)))
        XCTAssertTrue(picks.complete)
    }

    func testAPlanChangeNeedsWordsAndADenyDoesNot() {
        let plan = Approval(id: "p", kind: .plan, title: "", body: "1. x", terminal: .live, options: [])
        let tool = Approval(id: "t", kind: .tool, title: "", body: "", terminal: .live, options: [])
        XCTAssertFalse(ApprovalCard.sends("", in: plan))
        XCTAssertFalse(ApprovalCard.sends(" \n\t", in: plan))
        XCTAssertTrue(ApprovalCard.sends("add tests", in: plan))
        XCTAssertTrue(ApprovalCard.sends("", in: tool), "a deny with no reason sends the default reason")
    }

    // MARK: Plan text

    private func rows(_ plan: String, file: StaticString = #filePath, line: UInt = #line) -> [Substring] {
        guard case .rows(let rows) = PlanText(plan) else {
            XCTFail("a long plan is not rows", file: file, line: line)
            return []
        }
        return rows
    }

    private func isStrong(_ text: AttributedString) -> Bool {
        !text.runs.isEmpty && text.runs.allSatisfy { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
    }

    func testAShortPlanIsOneStyledTextWithItsLines() {
        guard case .whole(let styled) = PlanText("\n1. Make **x**\n\n2. Test it\n") else { return XCTFail("a short plan is not whole") }
        XCTAssertEqual(String(styled.characters), "\n1. Make x\n\n2. Test it\n")
        XCTAssertTrue(styled.runs.contains { String(styled.characters[$0.range]) == "x" && $0.inlinePresentationIntent == .stronglyEmphasized })
    }

    /// Each line is styled by itself, so a long plan and a short one show a style the same way: in its line, and with its
    /// marks when it spans a line break.
    func testALongPlanShowsItsStylesAsAShortPlanDoes() {
        let text = "Make **x** now\n**spans\nlines**"
        guard case .whole(let short) = PlanText(text) else { return XCTFail("a short plan is not whole") }
        let long = rows(text + "\n" + String(repeating: "word ", count: 1000))
        XCTAssertEqual(String(short.characters).split(separator: "\n").map(String.init), long.prefix(3).map { String(PlanText.styled($0).characters) })
        XCTAssertEqual(long.prefix(3).map { String(PlanText.styled($0).characters) }, ["Make x now", "**spans", "lines**"])
        XCTAssertTrue(isStrong(PlanText.styled("**x**")))
    }

    func testALongLineIsCutIntoRowsAtASpaceAndNoTextIsLost() {
        let words = (0..<1200).map { "w\($0 % 10)xx" }.joined(separator: " ")
        let plan = words + "\n\n" + String(repeating: "a", count: 2500) + "\nend\n"
        let rows = rows(plan)
        XCTAssertTrue(rows.allSatisfy { $0.count <= PlanText.rowLength }, "a row is longer than its limit")
        XCTAssertEqual(rows.map(\.count), [1000, 1000, 1000, 1000, 1000, 999, 0, 1000, 1000, 500, 3, 0])
        XCTAssertTrue(rows.prefix(5).allSatisfy { $0.hasSuffix(" ") }, "a row was cut in a word")
        XCTAssertEqual(rows.joined(), plan.replacingOccurrences(of: "\n", with: ""))
    }
}
