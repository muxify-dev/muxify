import XCTest
@testable import MuxifyCore

/// The one list of the Sessions of several Environments (ADR 0143), as the phone orders its Sessions view (phone ADR 0085).
final class OneSessionListTests: XCTestCase {
    private func entry(_ name: String, on environment: String = "Local", activity: Int) -> OneSessionList.Entry {
        OneSessionList.Entry(environment: environment, rank: environment == "Local" ? 0 : 1, session: "$" + name, name: name,
                           activity: activity)
    }

    private func names(_ entries: [OneSessionList.Entry]) -> [String] { entries.map(\.name) }

    func testTheMostRecentActivityComesFirstAndATieGoesToTheEnvironmentThenToTheName() {
        let entries = [entry("a", activity: 10), entry("b", on: "Hetzner", activity: 30), entry("d", on: "Hetzner", activity: 10),
                       entry("c", activity: 30)]
        XCTAssertEqual(names(OneSessionList.arrange(nil, entries)), ["c", "b", "a", "d"])
    }

    func testTheOrderStaysWhileActivityChangesAndANewSessionGoesAtTheEnd() {
        let frozen = OneSessionList.freeze(nil, [entry("a", activity: 30), entry("b", on: "Hetzner", activity: 20)])
        let later = [entry("a", activity: 30), entry("b", on: "Hetzner", activity: 50), entry("n", activity: 60)]
        XCTAssertEqual(names(OneSessionList.arrange(frozen, later)), ["a", "b", "n"],
                       "b stays below a after its activity, and the new n goes at the end")
        XCTAssertEqual(names(OneSessionList.arrange(frozen, [entry("b", on: "Hetzner", activity: 20)])), ["b"], "a gone Session leaves")
    }

    func testTheFirstSessionsOfAnEnvironmentGoInAmongTheOthersByActivity() {
        let frozen = OneSessionList.freeze(nil, [entry("a", activity: 30), entry("c", activity: 10)])
        let later = [entry("a", activity: 30), entry("c", activity: 10), entry("b", on: "Hetzner", activity: 20)]
        XCTAssertEqual(names(OneSessionList.arrange(frozen, later)), ["a", "b", "c"])
        let settled = OneSessionList.freeze(frozen, later)
        XCTAssertEqual(settled.environments, ["Local", "Hetzner"])
        XCTAssertEqual(names(OneSessionList.arrange(settled, later + [entry("e", on: "Hetzner", activity: 40)])), ["a", "b", "c", "e"],
                       "once seen, a new Session of the Environment goes at the end")
    }

    func testAnEnvironmentThatListsNoSessionIsSeenAgainOnlyWithItsNextSessions() {
        let frozen = OneSessionList.freeze(nil, [entry("a", activity: 30), entry("b", on: "Hetzner", activity: 20)])
        let without = OneSessionList.freeze(frozen, [entry("a", activity: 30)])
        XCTAssertEqual(without.environments, ["Local"])
        XCTAssertEqual(names(OneSessionList.arrange(without, [entry("a", activity: 30), entry("b", on: "Hetzner", activity: 40)])),
                       ["b", "a"], "Hetzner's Sessions go in by activity again")
    }

    func testFreezingTheSameSessionsAgainKeepsTheOrder() {
        let entries = [entry("a", activity: 10), entry("b", on: "Hetzner", activity: 20)]
        let frozen = OneSessionList.freeze(nil, entries)
        XCTAssertEqual(OneSessionList.freeze(frozen, entries), frozen)
    }
}
