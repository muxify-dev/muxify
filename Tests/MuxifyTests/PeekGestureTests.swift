import XCTest
@testable import MuxifyCore

final class PeekGestureTests: XCTestCase {
    private var gesture: PeekGesture = {
        var gesture = PeekGesture()
        gesture.configure(.init(tap: 0.3, gap: 0.4))
        return gesture
    }()

    private func send(_ event: PeekGesture.Event, at time: TimeInterval) -> KeyTrigger.Modifiers? {
        gesture.receive(event, at: time)
    }

    func testTapThenPressOpensOnTheSecondPress() {
        XCTAssertNil(send(.modifiers(.control), at: 0))
        XCTAssertNil(send(.modifiers([]), at: 0.1))
        XCTAssertEqual(send(.modifiers(.control), at: 0.3), .control)
        XCTAssertEqual(gesture.phase, .secondPress(.control))
        XCTAssertNil(send(.modifiers([]), at: 5))
        XCTAssertEqual(gesture.phase, .idle)
    }

    func testAKeyThatOnlyMacOSSawSpoilsThePress() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.unseenKey, at: 0.1)
        _ = send(.modifiers([]), at: 0.1)
        XCTAssertEqual(gesture.phase, .idle)
        XCTAssertNil(send(.modifiers(.control), at: 0.2), "the press with a key in it counted as a tap")
    }

    func testLimitsAreInclusive() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.modifiers([]), at: 0.3)
        XCTAssertEqual(send(.modifiers(.control), at: 0.7), .control)
    }

    func testALongPressIsNoTapAndNeitherIsATapAfterTheGap() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.modifiers([]), at: 0.31)
        XCTAssertNil(send(.modifiers(.control), at: 0.4), "a resting finger")
        _ = send(.modifiers([]), at: 0.5)

        _ = send(.modifiers(.control), at: 1)
        _ = send(.modifiers([]), at: 1.1)
        XCTAssertNil(send(.modifiers(.control), at: 1.501), "the gap passed")
        _ = send(.modifiers([]), at: 1.6)
        XCTAssertEqual(send(.modifiers(.control), at: 1.7), .control, "the late press is a new first tap")
    }

    func testAKeyAnotherModifierOrAClickSpoilsTheTap() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.keyDown(13), at: 0.05)
        _ = send(.keyUp(13), at: 0.1)
        _ = send(.modifiers([]), at: 0.15)
        XCTAssertNil(send(.modifiers(.control), at: 0.2), "Control-W")

        _ = send(.modifiers([]), at: 1)
        _ = send(.modifiers(.control), at: 1.1)
        _ = send(.modifiers([.control, .shift]), at: 1.15)
        _ = send(.modifiers([]), at: 1.2)
        XCTAssertNil(send(.modifiers(.control), at: 1.25), "another modifier")

        _ = send(.modifiers([]), at: 2)
        _ = send(.modifiers(.control), at: 2.1)
        _ = send(.mouseDown, at: 2.15)
        _ = send(.modifiers([]), at: 2.2)
        XCTAssertNil(send(.modifiers(.control), at: 2.25), "a Control-click")
    }

    func testAKeyOrClickBetweenTheTapsStartsOver() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.modifiers([]), at: 0.1)
        _ = send(.keyDown(0), at: 0.15)
        _ = send(.keyUp(0), at: 0.2)
        XCTAssertNil(send(.modifiers(.control), at: 0.25))
        _ = send(.modifiers([]), at: 0.3)
        _ = send(.mouseDown, at: 0.35)
        XCTAssertNil(send(.modifiers(.control), at: 0.4))
    }

    func testAKeyHeldBeforeTheModifierIsNoTap() {
        _ = send(.keyDown(0), at: 0)
        _ = send(.modifiers(.control), at: 0.1)
        _ = send(.modifiers([]), at: 0.15)
        XCTAssertNil(send(.modifiers(.control), at: 0.2))
    }

    func testKeysAndClicksWhileTheSecondPressIsDownKeepIt() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.modifiers([]), at: 0.1)
        _ = send(.modifiers(.control), at: 0.2)
        _ = send(.keyDown(18), at: 0.3)
        _ = send(.mouseDown, at: 0.35)
        XCTAssertEqual(gesture.phase, .secondPress(.control))
        _ = send(.modifiers([]), at: 0.4)
        XCTAssertEqual(gesture.phase, .spoiled, "the key is still down")
        _ = send(.keyUp(18), at: 0.5)
        XCTAssertEqual(gesture.phase, .idle)
    }

    func testResetAndATurnedOffDoubleTap() {
        _ = send(.modifiers(.control), at: 0)
        _ = send(.modifiers([]), at: 0.1)
        _ = send(.reset, at: 0.15)
        XCTAssertNil(send(.modifiers(.control), at: 0.2))

        gesture.configure(nil)
        _ = send(.modifiers([]), at: 1)
        _ = send(.modifiers(.control), at: 1.1)
        _ = send(.modifiers([]), at: 1.15)
        XCTAssertNil(send(.modifiers(.control), at: 1.2))
    }
}
