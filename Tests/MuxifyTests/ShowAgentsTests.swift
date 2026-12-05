import XCTest
@testable import MuxifyCore

final class ShowAgentsTests: XCTestCase {
    func testEachModeKeepsItsOwnValueAndStartsFromTheSingleEarlierOne() {
        let unset = ShowAgents(defaults: isolatedDefaults())
        XCTAssertTrue(unset[.board], "no stored value shows Agents in Topics")
        XCTAssertTrue(unset[.sessions], "no stored value shows Agents in Sessions")

        let hidden = isolatedDefaults()
        hidden.set(false, forKey: "agentsVisible")
        XCTAssertFalse(ShowAgents(defaults: hidden)[.board], "Topics starts from the earlier false")
        XCTAssertFalse(ShowAgents(defaults: hidden)[.sessions], "Sessions starts from the earlier false")

        let shown = isolatedDefaults()
        shown.set(true, forKey: "agentsVisible")
        var showAgents = ShowAgents(defaults: shown)
        showAgents[.board] = false
        XCTAssertFalse(ShowAgents(defaults: shown)[.board], "the Topics value is remembered")
        XCTAssertTrue(ShowAgents(defaults: shown)[.sessions], "the Sessions value still starts from the earlier value")
    }

    @MainActor
    func testTheConfigOfOneModeHidesItsAgentsOverShowAgentsAndLeavesTheOtherMode() {
        let store = store(on: FakeEnvironmentLink(), config: "sidebar:\n  agents:\n    sessions: false\n")
        store.sidebarMode = .sessions
        store.agentsVisible = true
        XCTAssertFalse(store.agentsVisible, "Show Agents showed the Agents that the Config hides in Sessions mode")
        store.sidebarMode = .board
        XCTAssertTrue(store.agentsVisible, "the Config for Sessions mode hid Agents in Topics mode")

        let neither = self.store(on: FakeEnvironmentLink(), config: "sidebar:\n  agents: false\n")
        for mode in [SidebarMode.board, .sessions] {
            neither.sidebarMode = mode
            neither.agentsVisible = true
            XCTAssertFalse(neither.agentsVisible, "Show Agents showed the Agents that sidebar.agents: false hides in \(mode)")
        }
    }
}
