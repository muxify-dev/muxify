import XCTest
@testable import MuxifyCore

final class PaneMinuteTests: XCTestCase {
    private func text(_ minute: PaneMinute) -> String? { minute.record(environment: "Local", pane: "%1")?.text }

    func testAKeyIsTimedToTheFirstOutputAfterIt() {
        var minute = PaneMinute()
        minute.output(bytes: 10, at: 0)
        for (typed, shown) in [(1.0, 1.01), (2.0, 2.03), (3.0, 3.5)] {
            minute.typed(at: typed)
            minute.typed(at: typed + 0.005)
            minute.output(bytes: 1, at: shown)
            minute.output(bytes: 1, at: shown + 0.1)
        }
        XCTAssertEqual(text(minute), "pane environment=Local pane=%1 bytes=16 outputs=7 reads=0 pauses=0 wait_ms.max=0.0 "
            + "echoes=3 echo_ms.p50=30.0 echo_ms.max=500.0")
    }

    func testAKeyWithNoOutputIsNotTimed() {
        var minute = PaneMinute()
        minute.typed(at: 0)
        minute.typed(at: 10)
        minute.output(bytes: 1, at: 20)
        XCTAssertEqual(text(minute), "pane environment=Local pane=%1 bytes=1 outputs=1 reads=0 pauses=0 wait_ms.max=0.0 silent_keys=2")
    }

    func testAKeyAtTheEndOfAMinuteIsTimedInTheNextOne() {
        var minute = PaneMinute()
        minute.typed(at: 59.9)
        XCTAssertNil(text(minute.take(at: 60)))
        minute.output(bytes: 1, at: 60.1)
        XCTAssertEqual(minute.take(at: 120).record(environment: "Local", pane: "%1")?["echo_ms.max"], "200.0")
        XCTAssertNil(text(minute), "nothing happened")
    }
}
