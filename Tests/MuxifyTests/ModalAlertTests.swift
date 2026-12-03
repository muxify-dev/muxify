import XCTest

@MainActor
final class ModalAlertTests: XCTestCase {
    func testAnAlertInATestFailsTheTestAndAnswersTheLastButton() {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("A test opened the alert \"Could not go there\"") }
        XCTExpectFailure("the test bundle fails each alert", options: options)
        let pressed = ModalAlert.show(ModalAlert.Request(title: "Could not go there", text: "No Window.",
                                                         buttons: ["Open", "Cancel"]))
        XCTAssertEqual(pressed, 1)
    }
}
