import PaneCore
import XCTest

final class LinkWatchTests: XCTestCase {
    let lost = DisconnectCause(.transportLost)
    var watch = LinkWatch()

    func testGraceEndsEvenIfATryHasNoAnswer() {
        let start = watch.handle(.closed(lost), at: .zero)
        XCTAssertEqual(start, [.shows(.suspect(retryAt: .zero)), .connect, .wake(at: .seconds(10))])
        XCTAssertEqual(watch.handle(.wake, at: .seconds(10)), [.shows(.down(retryAt: .zero))])
        XCTAssertEqual(watch.handle(.wake, at: .seconds(20)), [])
        XCTAssertEqual(watch.handle(.opened, at: .seconds(21)), [.shows(.up)])
        XCTAssertEqual(watch.handle(.wake, at: .seconds(22)), [])
    }

    func testTriesUseTheSameGraceAndOnlyTheLastDelayVaries() {
        var time = Duration.zero
        for (index, seconds) in [0, 1, 2, 5, 10, 24, 36].enumerated() {
            let luck = index == 6 ? 1.0 : 0.0
            let actions = watch.handle(.closed(lost), at: time, luck: luck)
            let next = time + .seconds(seconds)
            XCTAssertEqual(watch.state, time < .seconds(10) ? .suspect(retryAt: next) : .down(retryAt: next))
            if index == 4 {
                XCTAssertTrue(actions.contains(.wake(at: .seconds(10))))
                XCTAssertEqual(watch.handle(.wake, at: .seconds(10)), [.shows(.down(retryAt: next)), .wake(at: next)])
            }
            if seconds > 0 {
                XCTAssertTrue(watch.handle(.wake, at: next).contains(.connect))
            }
            time = next
        }
    }

    func testTypingShowsTheWaitAndTryNowCannotStartASecondClient() {
        _ = watch.handle(.closed(lost), at: .zero)
        _ = watch.handle(.closed(lost), at: .zero)
        XCTAssertEqual(watch.handle(.userActed, at: .zero), [.shows(.down(retryAt: .seconds(1))), .wake(at: .seconds(1))])
        XCTAssertTrue(watch.handle(.tryNow, at: .zero).contains(.connect))
        XCTAssertFalse(watch.handle(.tryNow, at: .zero).contains(.connect))
        XCTAssertFalse(watch.handle(.wake, at: .seconds(1)).contains(.connect))
    }

    func testRefusalStopsEvenAnEarlierTimerUntilAnExplicitTry() {
        for kind in [DisconnectCause.Kind.authentication, .hostKey, .serverMissing, .sessionEnded, .userClosed, .unknown] {
            var link = LinkWatch()
            _ = link.handle(.closed(lost), at: .zero)
            let reason = DisconnectCause(kind, detail: "reason")
            XCTAssertEqual(link.handle(.closed(reason), at: .zero), [.shows(.refused(reason))])
            XCTAssertEqual(link.handle(.wake, at: .seconds(10)), [])
            XCTAssertEqual(link.handle(.userActed, at: .seconds(10)), [])
            XCTAssertTrue(link.handle(.tryNow, at: .seconds(10)).contains(.connect))
        }
    }
}
