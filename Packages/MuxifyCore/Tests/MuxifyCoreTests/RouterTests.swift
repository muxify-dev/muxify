import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class RouterTests: XCTestCase {
    func testAnEmptyTopicPageEntersTheWindowThatAppears() {
        let target = WindowID(rawValue: "@2")!
        var router = Router()
        let page = Location.emptyTopic(.topic("work"))
        _ = router.handle(.go(page), .init(records: [TopicRecord(id: "work")]))
        let effects = router.handle(.read(1), .init(windows: [window("@2")], records: [TopicRecord(id: "work")],
                                                   entryWindows: [.topic("work"): target]))
        XCTAssertEqual(router.location, .window(target))
        XCTAssertTrue(effects.contains(.visit(.window(target))))
    }

    func testAGoChangesLocationBeforeTheCommandFinishesAndVisitsIt() throws {
        var router = Router()
        let target = id("@2")
        let effects = router.handle(.go(.window(target), readsOnArrival: true), .init(windows: [window("@2")]))
        let intent = try windowIntent(router)
        XCTAssertEqual(router.location, .window(target))
        XCTAssertEqual(effects, [.visit(.window(target)), .switchClient(target, intent: intent.id)])
        XCTAssertEqual(router.handle(.commandFinished(intent.id, .success, lastStartedRead: 4), .init()), [.enterRead(target)])
    }

    func testAGoToAPageCancelsAWindowIntentAndDoesNotMoveTheClient() throws {
        var router = Router()
        _ = router.handle(.go(.window(id("@1"))), .init())
        let old = try windowIntent(router)
        let page = Location.emptyTopic(.topic("work"))
        XCTAssertEqual(router.handle(.go(page), .init()), [.visit(page)])
        XCTAssertNil(router.intent)
        XCTAssertTrue(router.handle(.commandFinished(old.id, .failure, lastStartedRead: 1), .init()).isEmpty)
        XCTAssertEqual(router.location, page)
    }

    func testAReadBeforeCompletionCannotRecoverAMissingTarget() throws {
        var router = Router()
        let facts = Router.Facts(windows: [window("@1"), window("@2")], ownClientWindow: id("@1"))
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.window(id("@2"))), facts)
        let pending = try windowIntent(router)
        let old = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"))
        XCTAssertTrue(router.handle(.read(2), old).isEmpty)
        XCTAssertEqual(router.location, .window(id("@2")))
        XCTAssertEqual(router.intent, .window(pending))
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 3), facts)
        XCTAssertTrue(router.handle(.read(3), old).isEmpty)
        XCTAssertEqual(router.location, .window(id("@2")))
        XCTAssertNotNil(router.intent)
        _ = router.handle(.read(4), .init(windows: facts.windows, ownClientWindow: id("@2")))
        XCTAssertNil(router.intent)
        XCTAssertEqual(router.location, .window(id("@2")))
    }

    func testTmuxMovingTheClientBackBeforeAnyReadSawTheGoIsFollowed() throws {
        var router = Router()
        let windows = [window("@1"), window("@2")]
        _ = router.handle(.read(1), .init(windows: windows, ownClientWindow: id("@1")))
        _ = router.handle(.go(.window(id("@2"))), .init(windows: windows, ownClientWindow: id("@1")))
        let pending = try windowIntent(router)
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 1), .init(windows: windows))
        // Another tmux client moved the Terminal's Client back to @1 before the app read tmux again.
        let effects = router.handle(.read(2), .init(windows: windows, ownClientWindow: id("@1")))
        XCTAssertEqual(router.location, .window(id("@1")))
        XCTAssertEqual(effects, [.visit(.window(id("@1")))])
    }

    func testATopicResultThatLeftTheClientWhereTheLastReadSawItKeepsItsLocation() throws {
        var router = Router()
        let windows = [window("@1"), window("@2")]
        _ = router.handle(.read(1), .init(windows: windows, ownClientWindow: id("@2")))
        _ = router.handle(.result(.window(id("@1")), lastStartedRead: 1), .init(windows: windows))
        // A request that moved a running Session into a Topic ran its own tmux commands, and the Client stayed.
        XCTAssertTrue(router.handle(.read(2), .init(windows: windows, ownClientWindow: id("@2"))).isEmpty)
        XCTAssertEqual(router.location, .window(id("@1")))
    }

    func testAFreshReadEndsAnIntentWithoutATimeLimit() throws {
        var router = Router()
        let facts = Router.Facts(windows: [window("@1"), window("@2"), window("@3")], ownClientWindow: id("@1"))
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.window(id("@2"))), facts)
        let pending = try windowIntent(router)
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 2), facts)
        let later = Router.Facts(windows: facts.windows, ownClientWindow: id("@3"), now: .distantFuture)
        _ = router.handle(.read(3), later)
        XCTAssertNil(router.intent)
        XCTAssertEqual(router.location, .window(id("@3")))
    }

    func testAnOldReadCannotCompleteAnIntentEvenWhenTheClientMatches() throws {
        var router = Router()
        let facts = Router.Facts(windows: [window("@2")], ownClientWindow: id("@2"))
        _ = router.handle(.go(.window(id("@2"))), facts)
        let pending = try windowIntent(router)
        _ = router.handle(.read(1), facts)
        XCTAssertNotNil(router.intent)
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 2), facts)
        _ = router.handle(.read(2), facts)
        XCTAssertNotNil(router.intent)
        _ = router.handle(.read(3), facts)
        XCTAssertNil(router.intent)
    }

    func testACompletedIntentStaysWhenTheClientIsAtItsTargetAndNextReadsDoNotMoveIt() throws {
        var router = Router()
        let windows = [window("@1"), window("@2")]
        _ = router.handle(.read(1), .init(windows: windows, ownClientWindow: id("@1")))
        _ = router.handle(.go(.window(id("@2"))), .init(windows: windows, ownClientWindow: id("@1")))
        let pending = try windowIntent(router)
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 2), .init(windows: windows))
        let arrived = Router.Facts(windows: windows, ownClientWindow: id("@2"))
        XCTAssertTrue(router.handle(.read(3), arrived).isEmpty)
        XCTAssertTrue(router.handle(.read(4), arrived).isEmpty)
        XCTAssertNil(router.intent)
        XCTAssertEqual(router.location, .window(id("@2")))
    }

    func testAnEarlierCommandCannotFinishANewerIntentToTheSameWindow() throws {
        var router = Router()
        _ = router.handle(.go(.window(id("@1"))), .init())
        let first = try windowIntent(router)
        _ = router.handle(.go(.window(id("@2"))), .init())
        _ = router.handle(.go(.window(id("@1"))), .init())
        let latest = try windowIntent(router)
        XCTAssertNotEqual(first.id, latest.id)
        for result in [Router.CommandResult.success, .failure] {
            XCTAssertTrue(router.handle(.commandFinished(first.id, result, lastStartedRead: 4), .init()).isEmpty)
            XCTAssertEqual(router.intent, .window(latest))
            XCTAssertEqual(router.location, .window(id("@1")))
        }
    }

    func testACommandFailureRestoresAWindowOrAnEmptyTopicPage() throws {
        for origin in [Location.window(id("@1")), .emptyTopic(.topic("work"))] {
            var router = Router()
            _ = router.handle(.go(origin), .init())
            _ = router.handle(.go(.window(id("@2"))), .init())
            let pending = try windowIntent(router)
            _ = router.handle(.commandFinished(pending.id, .failure, lastStartedRead: 2), .init())
            XCTAssertEqual(router.location, origin)
            XCTAssertNil(router.intent)
        }
    }

    func testATopicResultUsesTheCompletionReadBarrierWithoutAnotherSwitch() throws {
        var router = Router()
        let target = id("@2")
        let effects = router.handle(.result(.window(target), lastStartedRead: 3), .init())
        XCTAssertEqual(effects, [.visit(.window(target))])
        XCTAssertEqual(try windowIntent(router).finishedBefore, 3)
        _ = router.handle(.read(3), .init(windows: [window("@1")], ownClientWindow: id("@1")))
        XCTAssertEqual(router.location, .window(target))
        _ = router.handle(.read(4), .init(windows: [window("@2")], ownClientWindow: target))
        XCTAssertNil(router.intent)
        XCTAssertEqual(router.location, .window(target))
        XCTAssertTrue(router.handle(.result(nil, lastStartedRead: 4), .init()).isEmpty)
        XCTAssertEqual(router.location, .window(target))
    }

    func testAClientMoveChangesAWindowOrPageButAnUnchangedClientLeavesAPage() {
        for origin in [Location.window(id("@1")), .emptyTopic(.topic("work")), .emptyTopic(.noTopic)] {
            var router = Router()
            let facts = Router.Facts(windows: [window("@1"), window("@2")], ownClientWindow: id("@1"), records: [TopicRecord(id: "work")])
            _ = router.handle(.read(1), facts)
            if origin.windowID == nil { _ = router.handle(.go(origin), facts) }
            _ = router.handle(.read(2), facts)
            XCTAssertEqual(router.location, origin)
            var moved = facts
            moved.ownClientWindow = id("@2")
            XCTAssertEqual(router.handle(.read(3), moved), [.visit(.window(id("@2")))])
            XCTAssertEqual(router.location, .window(id("@2")))
            XCTAssertNil(router.intent)
        }
    }

    func testASettledRecordKeepsItsPageAndForgetReturnsToTheClient() {
        var router = Router()
        var settled = TopicRecord(id: "work")
        settled.settledAt = "2026-10-24T12:00:00Z"
        let facts = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"), records: [settled])
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.emptyTopic(.topic("work"))), facts)
        XCTAssertTrue(router.handle(.read(2), facts).isEmpty)
        XCTAssertEqual(router.location, .emptyTopic(.topic("work")))
        var forgotten = facts
        forgotten.records = []
        XCTAssertEqual(router.handle(.read(3), forgotten), [.visit(.window(id("@1")))])
        XCTAssertEqual(router.location, .window(id("@1")))
    }

    func testNextTopicUsesItsEntryWindowAfterTheNextRead() {
        var router = Router()
        _ = router.handle(.go(.emptyTopic(.topic("old"))), .init())
        _ = router.handle(.settled(next: .topic("next")), .init())
        XCTAssertEqual(router.location, .emptyTopic(.topic("old")))
        let facts = Router.Facts(windows: [window("@1"), window("@2")], entryWindows: [.topic("next"): id("@2")])
        _ = router.handle(.read(1), facts)
        XCTAssertEqual(router.location, .window(id("@2")))
    }

    func testNextTopicWithoutAWindowShowsItsPageAndAMissingBoardSessionShowsNoTopic() {
        for (next, expected) in [(TopicGroupID.topic("work"), TopicGroupID.topic("work")), (.noTopic, .noTopic), (.session("$1"), .noTopic)] {
            var router = Router()
            _ = router.handle(.settled(next: next), .init())
            XCTAssertEqual(router.handle(.read(1), .init()), [.visit(.emptyTopic(expected))])
            XCTAssertEqual(router.location, .emptyTopic(expected))
            XCTAssertNil(router.intent)
        }
    }

    func testADormantBoardSessionShowsItsPageEntersItsWindowWhenItAppearsAndLeavesWhenItLeavesTheBoard() {
        let page = Location.emptyTopic(.session("g1"))
        var router = Router()
        let dormant = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"), boardSessions: ["g1"])
        _ = router.handle(.settled(next: .session("g1")), dormant)
        XCTAssertEqual(router.handle(.read(1), dormant), [.visit(page)], "Next Topic shows the Dormant Board Session's own page")
        XCTAssertTrue(router.handle(.read(2), dormant).isEmpty, "the page stays while the Board Session is Dormant")

        var reopened = dormant
        reopened.windows.append(window("@2"))
        reopened.entryWindows = [.session("g1"): id("@2")]
        _ = router.handle(.read(3), reopened)
        XCTAssertEqual(router.location, .window(id("@2")), "a Session made again elsewhere replaces the page")

        _ = router.handle(.go(page), dormant)
        var benched = dormant
        benched.boardSessions = []
        XCTAssertEqual(router.handle(.topicsChanged, benched), [.visit(.window(id("@1")))], "Bench of the Board Session ends its page")
    }

    func testAClosedLocationFollowsTheWindowTmuxMovedTheClientToWithoutASwitch() {
        let before = [window("@1"), window("@2"), window("@3")]
        var router = Router()
        _ = router.handle(.read(1), .init(windows: before, ownClientWindow: id("@3")))
        _ = router.handle(.read(2), .init(windows: before, ownClientWindow: id("@1")))
        _ = router.handle(.read(3), .init(windows: before, ownClientWindow: id("@2")))
        XCTAssertEqual(router.location, .window(id("@2")))
        let effects = router.handle(.read(4), .init(windows: [before[0], before[2]], ownClientWindow: id("@1")))
        XCTAssertEqual(router.location, .window(id("@1")), "tmux's last Window, not @3, the next by index")
        XCTAssertEqual(effects, [.visit(.window(id("@1"))), .enterRead(id("@1"))])
        XCTAssertNil(router.intent)
        XCTAssertTrue(router.handle(.read(5), .init(windows: [before[0], before[2]], ownClientWindow: id("@1"))).isEmpty)
    }

    func testAClosedLocationClearsAPendingRequestAndFollowsTheClient() {
        let before = [window("@1"), window("@2"), window("@3")]
        var router = Router()
        _ = router.handle(.read(1), .init(windows: before, ownClientWindow: id("@2")))
        _ = router.handle(.request(.window("@9"), at: Date()), .init(windows: before))
        let effects = router.handle(.read(2), .init(windows: [before[0], before[2]], ownClientWindow: id("@3"),
                                                    now: Date().addingTimeInterval(10)))
        XCTAssertEqual(router.location, .window(id("@3")))
        XCTAssertEqual(effects, [.visit(.window(id("@3"))), .enterRead(id("@3"))])
        XCTAssertNil(router.intent)
    }

    func testAClosedLocationWithoutAClientClearsAndTheAttachPathPicks() throws {
        let before = [window("@1"), window("@2"), window("@3")]
        for (remembered, target) in [(Optional(id("@3")), id("@3")), (nil, id("@1"))] {
            var router = Router()
            _ = router.handle(.read(1), .init(windows: before, ownClientWindow: id("@3")))
            _ = router.handle(.read(2), .init(windows: before, ownClientWindow: id("@2")))
            XCTAssertTrue(router.handle(.read(3), .init(windows: [before[0], before[2]], hasTerminal: false)).isEmpty)
            XCTAssertNil(router.location)
            let effects = router.handle(.read(4), .init(windows: [before[0], before[2]], hasTerminal: false,
                                                        allowAttach: true, rememberedWindow: remembered,
                                                        initialWindow: id("@1")))
            XCTAssertEqual(router.location, .window(target))
            XCTAssertEqual(effects, [.visit(.window(target)), .attach(target, intent: try windowIntent(router).id)])
        }
    }

    func testAWindowOrSessionRequestWaitsUntilTheReadListsItsWindow() {
        let now = Date(timeIntervalSince1970: 100)
        for request in [SelectRequest.window("@2"), .session("made")] {
            var router = Router()
            _ = router.handle(.request(request, at: now), .init(now: now))
            XCTAssertNotNil(router.intent)
            _ = router.handle(.read(1), .init(windows: [window("@1")], now: now.addingTimeInterval(1)))
            XCTAssertNotNil(router.intent)
            _ = router.handle(.read(2), .init(windows: [window("@1"), window("@2", sessionName: "made")], now: now.addingTimeInterval(2)))
            XCTAssertEqual(router.location, .window(id("@2")))
        }
    }

    func testASessionRequestUsesItsActiveWindowOrItsFirstWindow() {
        for active in [true, false] {
            var router = Router()
            let windows = [window("@1", active: false), window("@2", active: active)]
            _ = router.handle(.request(.session("test"), at: .distantPast), .init(windows: windows, now: .distantPast))
            XCTAssertEqual(router.location, .window(id(active ? "@2" : "@1")))
        }
    }

    func testARequestExpiresWithoutAffectingTheLocation() {
        var router = Router()
        let now = Date(timeIntervalSince1970: 100)
        _ = router.handle(.go(.emptyTopic(.noTopic)), .init())
        _ = router.handle(.request(.window("@9"), at: now), .init(now: now))
        _ = router.handle(.read(1), .init(now: now.addingTimeInterval(6)))
        XCTAssertNil(router.intent)
        XCTAssertEqual(router.location, .emptyTopic(.noTopic))
    }

    func testATopicRequestUsesOnlyOpenRecordsAndDelegatesReopenOnARead() {
        var router = Router()
        let now = Date(timeIntervalSince1970: 100)
        let record = TopicRecord(id: "work")
        let facts = Router.Facts(records: [record], now: now)
        XCTAssertTrue(router.handle(.request(.topic("work"), at: now), facts).isEmpty)
        var settled = facts
        settled.records[0].settledAt = "2026-10-24T12:00:00Z"
        XCTAssertTrue(router.handle(.read(1), settled).isEmpty)
        XCTAssertNotNil(router.intent)
        XCTAssertEqual(router.handle(.read(2), facts), [.requestTopic(.topic("work"))])
        XCTAssertNil(router.intent)
    }

    func testARequestBeforeStartupWaitsForAReadThatCanAttach() throws {
        var router = Router()
        let now = Date(timeIntervalSince1970: 100)
        var facts = Router.Facts(windows: [window("@2")], hasTerminal: false, now: now)
        XCTAssertTrue(router.handle(.request(.window("@2"), at: now), facts).isEmpty)
        XCTAssertTrue(router.handle(.read(1), facts).isEmpty)
        XCTAssertNil(router.location)
        facts.allowAttach = true
        let effects = router.handle(.read(2), facts)
        let pending = try windowIntent(router)
        XCTAssertEqual(router.location, .window(id("@2")))
        XCTAssertTrue(effects.contains(.attach(id("@2"), intent: pending.id)))
    }

    func testAttachUsesAnIntentBeforeTheRememberedAndInitialWindows() throws {
        var router = Router()
        _ = router.handle(.result(.window(id("@3")), lastStartedRead: 1), .init())
        let pending = try windowIntent(router)
        let facts = Router.Facts(windows: [window("@1"), window("@2"), window("@3")], hasTerminal: false,
                                 allowAttach: true, rememberedWindow: id("@2"), initialWindow: id("@1"))
        let attachment = router.handle(.read(1), facts)
        let attaching = try windowIntent(router)
        XCTAssertNotEqual(attaching.id, pending.id)
        XCTAssertNil(attaching.finishedBefore)
        XCTAssertEqual(attachment, [.attach(id("@3"), intent: attaching.id)])
        for (remembered, target) in [(Optional(id("@2")), id("@2")), (nil, id("@1")), (Optional(id("@9")), id("@1"))] {
            var fresh = Router()
            var next = facts
            next.rememberedWindow = remembered
            let effects = fresh.handle(.read(1), next)
            XCTAssertEqual(fresh.location, .window(target))
            XCTAssertTrue(effects.contains(.attach(target, intent: try windowIntent(fresh).id)))
        }
    }

    func testAServerWithNoSessionRoutesToChoosingWhereToStartAndStartsNoSession() {
        var router = Router()
        XCTAssertTrue(router.handle(.read(1), .init(hasTerminal: false)).isEmpty)
        XCTAssertEqual(router.handle(.read(2), .init(hasTerminal: false, allowAttach: true)), [.chooseWhereToStart],
                       "no attach that would make a Session such as main")
        XCTAssertNil(router.location)
        XCTAssertNil(router.intent)
        XCTAssertTrue(router.handle(.read(3), .init(hasTerminal: true, allowAttach: true)).isEmpty, "a Client already shows something")
    }

    func testAnExplicitAttachWithoutAWindowStillAsksForOne() {
        var router = Router()
        XCTAssertEqual(router.handle(.attach(nil), .init(hasTerminal: false)), [.attach(nil, intent: 1)],
                       "a Remote Environment's connection names no Window")
    }

    func testAnEmptyTopicPageDoesNotAttachATerminal() {
        for group in [TopicGroupID.topic("work"), .noTopic] {
            var router = Router()
            let facts = Router.Facts(windows: [window("@1")], records: [TopicRecord(id: "work")],
                                     hasTerminal: false, allowAttach: true, initialWindow: id("@1"))
            _ = router.handle(.go(.emptyTopic(group)), facts)
            XCTAssertTrue(router.handle(.read(1), facts).isEmpty)
            XCTAssertEqual(router.location, .emptyTopic(group))
        }
    }

    func testANewServerClearsLocationAndHistoryWithoutReusingACommandID() throws {
        var router = Router()
        _ = router.handle(.go(.window(id("@1"))), .init())
        let old = try windowIntent(router)
        XCTAssertTrue(router.handle(.serverChanged, .init()).isEmpty)
        XCTAssertNil(router.location)
        XCTAssertNil(router.intent)
        _ = router.handle(.go(.window(id("@1"))), .init())
        let new = try windowIntent(router)
        XCTAssertNotEqual(new.id, old.id)
        _ = router.handle(.commandFinished(old.id, .failure, lastStartedRead: 9), .init())
        XCTAssertEqual(router.intent, .window(new))
    }

    func testTheSameEventsAndFactsProduceTheSameRouterAndEffects() {
        var first = Router()
        var second = Router()
        let facts = Router.Facts(windows: [window("@1")])
        let event = Router.Event.go(.window(id("@1")))
        XCTAssertEqual(first.handle(event, facts), second.handle(event, facts))
        XCTAssertEqual(first, second)
    }

    func testAnOldCommandCannotReplaceANewerPageButALaterExternalMoveCan() throws {
        var router = Router()
        var facts = Router.Facts(windows: [window("@1"), window("@2"), window("@3")],
                                 ownClientWindow: id("@1"), records: [TopicRecord(id: "work")])
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.window(id("@2"))), facts)
        let old = try windowIntent(router)
        let page = Location.emptyTopic(.topic("work"))
        _ = router.handle(.go(page), facts)
        facts.ownClientWindow = id("@2")
        _ = router.handle(.read(2), facts)
        XCTAssertEqual(router.location, page)
        _ = router.handle(.commandFinished(old.id, .success, lastStartedRead: 3), facts)
        facts.ownClientWindow = id("@1")
        _ = router.handle(.read(3), facts)
        facts.ownClientWindow = id("@2")
        _ = router.handle(.read(4), facts)
        XCTAssertEqual(router.location, page)
        facts.ownClientWindow = id("@3")
        _ = router.handle(.read(5), facts)
        XCTAssertEqual(router.location, .window(id("@3")))
    }

    func testACommandIssuedByAReadCannotReplaceANewerPage() throws {
        var router = Router()
        let now = Date(timeIntervalSince1970: 100)
        _ = router.handle(.request(.window("@2"), at: now), .init(now: now))
        var facts = Router.Facts(windows: [window("@1"), window("@2")], ownClientWindow: id("@1"), now: now)
        _ = router.handle(.read(1), facts)
        let pending = try windowIntent(router)
        _ = router.handle(.go(.emptyTopic(.noTopic)), facts)
        _ = router.handle(.commandFinished(pending.id, .success, lastStartedRead: 1), facts)
        facts.ownClientWindow = id("@2")
        _ = router.handle(.read(2), facts)
        XCTAssertEqual(router.location, .emptyTopic(.noTopic))
    }

    func testAnExternalMoveDuringAnOldCommandIsFollowedWhenTheCommandFails() throws {
        var router = Router()
        var facts = Router.Facts(windows: [window("@1"), window("@2"), window("@3")], ownClientWindow: id("@1"))
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.window(id("@2"))), facts)
        let pending = try windowIntent(router)
        _ = router.handle(.go(.emptyTopic(.noTopic)), facts)
        facts.ownClientWindow = id("@3")
        _ = router.handle(.read(2), facts)
        _ = router.handle(.commandFinished(pending.id, .failure, lastStartedRead: 2), facts)
        _ = router.handle(.read(3), facts)
        XCTAssertEqual(router.location, .window(id("@3")))
    }

    func testAnUntargetedAttachmentPreservesANewerPageWhenItsClientAppears() throws {
        var router = Router()
        let effects = router.handle(.attach(nil), .init(hasTerminal: false))
        let command = try attachmentID(effects)
        XCTAssertNil(router.intent)
        var facts = Router.Facts(windows: [window("@1")], records: [TopicRecord(id: "work")])
        let page = Location.emptyTopic(.topic("work"))
        _ = router.handle(.go(page), facts)
        _ = router.handle(.read(2), facts)
        facts.ownClientWindow = id("@1")
        _ = router.handle(.commandFinished(command, .success, lastStartedRead: 3), facts)
        _ = router.handle(.read(3), facts)
        _ = router.handle(.read(4), facts)
        XCTAssertEqual(router.location, page)
        facts.windows.append(window("@2"))
        facts.ownClientWindow = id("@2")
        _ = router.handle(.read(5), facts)
        XCTAssertEqual(router.location, .window(id("@2")))
    }

    func testAnUntargetedAttachmentInitializesLocationWhenItsClientAppears() throws {
        var router = Router()
        let command = try attachmentID(router.handle(.attach(nil), .init(hasTerminal: false)))
        let facts = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"))
        _ = router.handle(.commandFinished(command, .success, lastStartedRead: 2), facts)
        _ = router.handle(.read(2), facts)
        _ = router.handle(.read(3), facts)
        XCTAssertEqual(router.location, .window(id("@1")))
        XCTAssertNil(router.intent)
    }

    func testAFallbackAttachmentKeepsTheCLIRequestAndPreservesANewerPage() throws {
        var router = Router()
        let now = Date(timeIntervalSince1970: 100)
        var facts = Router.Facts(windows: [window("@1")], hasTerminal: false, allowAttach: true,
                                 initialWindow: id("@1"), now: now)
        _ = router.handle(.request(.window("@9"), at: now), facts)
        let command = try attachmentID(router.handle(.read(1), facts))
        XCTAssertEqual(router.intent, .request(.window("@9"), until: now.addingTimeInterval(5)))
        let page = Location.emptyTopic(.noTopic)
        _ = router.handle(.go(page), facts)
        facts.hasTerminal = true
        _ = router.handle(.read(2), facts)
        facts.ownClientWindow = id("@1")
        _ = router.handle(.commandFinished(command, .success, lastStartedRead: 3), facts)
        _ = router.handle(.read(4), facts)
        XCTAssertEqual(router.location, page)
    }

    func testAResolvedCLIWindowOrSessionRequestReadsOnArrival() throws {
        for request in [SelectRequest.window("@2"), .session("test")] {
            var router = Router()
            let facts = Router.Facts(windows: [window("@2")])
            _ = router.handle(.request(request, at: .distantPast), facts)
            let command = try windowIntent(router)
            XCTAssertEqual(router.handle(.commandFinished(command.id, .success, lastStartedRead: 1), facts), [.enterRead(id("@2"))])
        }
    }

    func testASuccessfulSupersededCommandStillReadsItsWindowOnce() throws {
        var router = Router()
        let facts = Router.Facts(windows: [window("@1"), window("@2")])
        _ = router.handle(.read(1), .init(windows: facts.windows, ownClientWindow: id("@1")))
        _ = router.handle(.go(.window(id("@2")), readsOnArrival: true), facts)
        let second = try windowIntent(router)
        _ = router.handle(.go(.window(id("@1")), readsOnArrival: true), facts)
        let latest = try windowIntent(router)
        XCTAssertEqual(router.handle(.commandFinished(second.id, .success, lastStartedRead: 2), facts), [.enterRead(id("@2"))])
        XCTAssertEqual(router.intent, .window(latest))
        XCTAssertEqual(router.location, .window(id("@1")))
        XCTAssertTrue(router.handle(.commandFinished(second.id, .success, lastStartedRead: 2), facts).isEmpty)
    }

    func testTopicArrivalAndNextTopicReadOnArrival() throws {
        let facts = Router.Facts(windows: [window("@2")], records: [TopicRecord(id: "work")],
                                 entryWindows: [.topic("work"): id("@2")])
        for origin in [Router.Event.go(.emptyTopic(.topic("work"))), .settled(next: .topic("work"))] {
            var router = Router()
            _ = router.handle(origin, facts)
            _ = router.handle(.read(1), facts)
            let command = try windowIntent(router)
            XCTAssertEqual(router.handle(.commandFinished(command.id, .success, lastStartedRead: 1), facts), [.enterRead(id("@2"))])
        }
    }

    func testAKnownAttachmentWaitsForItsClientAndPreservesANewerPage() throws {
        var router = Router()
        var facts = Router.Facts(windows: [window("@1")], hasTerminal: false)
        let command = try attachmentID(router.handle(.attach(id("@1"), readsOnArrival: true), facts))
        XCTAssertEqual(router.location, .window(id("@1")))
        facts.hasTerminal = true
        _ = router.handle(.read(1), facts)
        XCTAssertNotNil(router.intent)
        let page = Location.emptyTopic(.noTopic)
        _ = router.handle(.go(page), facts)
        _ = router.handle(.read(2), facts)
        facts.ownClientWindow = id("@1")
        XCTAssertEqual(router.handle(.commandFinished(command, .success, lastStartedRead: 3), facts), [.enterRead(id("@1"))])
        _ = router.handle(.read(4), facts)
        XCTAssertEqual(router.location, page)
    }

    func testAnAttachmentFailureRestoresItsOriginAndStopsSuppressingClientMoves() throws {
        for target in [Optional(id("@1")), nil] {
            var router = Router()
            let page = Location.emptyTopic(.noTopic)
            _ = router.handle(.go(page), .init())
            let command = try attachmentID(router.handle(.attach(target), .init(hasTerminal: false)))
            _ = router.handle(.commandFinished(command, .failure, lastStartedRead: 1), .init())
            XCTAssertEqual(router.location, page)
            XCTAssertNil(router.intent)
            _ = router.handle(.read(2), .init(windows: [window("@2")], ownClientWindow: id("@2")))
            XCTAssertEqual(router.location, .window(id("@2")))
        }
    }

    func testAttachingATopicResultStartsANewCompletionBarrier() throws {
        var router = Router()
        _ = router.handle(.result(.window(id("@1")), lastStartedRead: 1), .init())
        var facts = Router.Facts(windows: [window("@1")], hasTerminal: false, allowAttach: true)
        let command = try attachmentID(router.handle(.read(1), facts))
        facts.hasTerminal = true
        _ = router.handle(.read(2), facts)
        XCTAssertNotNil(router.intent)
        _ = router.handle(.go(.emptyTopic(.noTopic)), facts)
        facts.ownClientWindow = id("@1")
        _ = router.handle(.commandFinished(command, .success, lastStartedRead: 3), facts)
        _ = router.handle(.read(4), facts)
        XCTAssertEqual(router.location, .emptyTopic(.noTopic))
    }

    func testABoardSessionPageStaysWhileItsCardIsOnTheBoardAndTheClientDoesNotMove() {
        var router = Router()
        let facts = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"), boardSessions: ["s"])
        _ = router.handle(.read(1), facts)
        let page = Location.emptyTopic(.session("s"))
        XCTAssertEqual(router.handle(.go(page), facts), [.visit(page)], "the page moves no Client")
        XCTAssertTrue(router.handle(.read(2), facts).isEmpty)
        XCTAssertEqual(router.location, page)
    }

    func testABoardSessionPageWhoseCardLeftTheBoardMovesToTheWindowOfTheClient() {
        var router = Router()
        let facts = Router.Facts(windows: [window("@1")], ownClientWindow: id("@1"), boardSessions: ["s"])
        _ = router.handle(.read(1), facts)
        _ = router.handle(.go(.emptyTopic(.session("s"))), facts)
        XCTAssertTrue(router.handle(.topicsChanged, facts).isEmpty, "the page stays while its card is on the Board")
        var raised = facts
        raised.boardSessions = []
        XCTAssertEqual(router.handle(.topicsChanged, raised), [.visit(.window(id("@1")))])
        XCTAssertEqual(router.location, .window(id("@1")))
    }

    private func attachmentID(_ effects: [Router.Effect], file: StaticString = #filePath, line: UInt = #line) throws -> Router.IntentID {
        for effect in effects {
            if case .attach(_, let command) = effect {
                return try XCTUnwrap(command, "Every attachment needs a command ID", file: file, line: line)
            }
        }
        XCTFail("Expected an attachment", file: file, line: line)
        throw NSError(domain: "RouterTests", code: 2)
    }

    private func id(_ value: String) -> WindowID { WindowID(rawValue: value)! }

    private func windowIntent(_ router: Router, file: StaticString = #filePath, line: UInt = #line) throws -> Router.WindowIntent {
        guard case .window(let pending) = router.intent else {
            XCTFail("Expected a Window Intent", file: file, line: line)
            throw NSError(domain: "RouterTests", code: 1)
        }
        return pending
    }

    private func window(_ id: String, sessionID: String = "$1", sessionName: String = "test", active: Bool = true) -> TmuxWindow {
        .fixture(id: id, sessionID: sessionID, sessionName: sessionName, path: "/", command: "sh", isActive: active)
    }
}
