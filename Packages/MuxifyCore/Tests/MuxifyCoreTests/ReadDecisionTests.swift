import XCTest
@testable import MuxifyCore

final class ReadDecisionTests: XCTestCase {
    private let topic = TopicRecord(id: "topic", title: "Fix", slug: "fix")

    private func agent(_ pane: String, _ status: AgentStatus? = .done, unread: Bool) -> Agent {
        Agent(paneID: pane, kind: .claude, status: status, unread: unread, windowID: "@1", sessionID: "$1",
              sessionName: "s", windowIndex: 0, windowTitle: "Agent", label: "Agent")
    }

    private func decide(_ change: ReadChange, _ place: ReadPlan.Place, agents: [Agent], zoomed: Bool = true,
                        busy: Bool = false, writable: Bool = true) -> ReadPlan.Decision {
        ReadPlan.decide(change, in: place, records: [topic], agents: agents,
                        windows: [.fixture(paneCount: 3, topicID: "topic", activePaneID: "%1", isZoomed: zoomed)],
                        busy: busy, agentsWritable: writable)
    }

    func testReadOfAZoomedPaneWithNothingUnreadNamesTheHiddenUnreadPanes() {
        let agents = [agent("%1", unread: false), agent("%2", unread: true), agent("%3", .failed, unread: true)]
        XCTAssertEqual(decide(.read, .pane("%1"), agents: agents), .refused(.onlyHiddenByZoom(hiddenPanes: 2)))
    }

    func testReadOfAZoomedPaneCountsTheUnreadPanesItLeaves() {
        let agents = [agent("%1", unread: true), agent("%2", unread: true), agent("%3", unread: false)]
        XCTAssertEqual(decide(.read, .pane("%1"), agents: agents),
                       .change(TopicReadChange(paneIDs: [PaneID(rawValue: "%1")!]), hiddenUnreadPanes: 1))
    }

    func testReadOfAZoomedPaneWithNoOtherUnreadPaneHidesNothing() {
        let agents = [agent("%1", unread: true), agent("%2", unread: false)]
        XCTAssertEqual(decide(.read, .pane("%1"), agents: agents),
                       .change(TopicReadChange(paneIDs: [PaneID(rawValue: "%1")!]), hiddenUnreadPanes: 0))
        XCTAssertEqual(decide(.read, .pane("%1"), agents: [agent("%1", unread: false), agent("%2", unread: false)]),
                       .refused(.nothingToChange))
    }

    func testAPaneThatIsNotZoomedHidesNoPanes() {
        let agents = [agent("%1", unread: false), agent("%2", unread: true)]
        XCTAssertEqual(decide(.read, .pane("%1"), agents: agents, zoomed: false), .refused(.nothingToChange),
                       "a Pane row names its own Pane, and the Window shows the others")
        XCTAssertEqual(decide(.read, .pane("%2"), agents: agents),
                       .change(TopicReadChange(paneIDs: [PaneID(rawValue: "%2")!]), hiddenUnreadPanes: 0),
                       "only the Zoomed Pane hides the other Panes")
    }

    func testUnreadOfAZoomedPaneDoesNotCountHiddenPanes() {
        let agents = [agent("%1", unread: false), agent("%2", unread: true)]
        XCTAssertEqual(decide(.unread, .pane("%1"), agents: agents),
                       .change(TopicReadChange(paneIDs: [PaneID(rawValue: "%1")!]), hiddenUnreadPanes: 0))
        XCTAssertEqual(decide(.unread, .pane("%1"), agents: [agent("%1", .working, unread: false), agent("%2", unread: true)]),
                       .refused(.nothingToChange), "a working Agent does not become Unread")
    }

    func testAWindowWithNothingToChangeIsRefused() {
        XCTAssertEqual(decide(.read, .window("@1"), agents: [agent("%1", unread: false)]), .refused(.nothingToChange))
    }

    func testBusyRefusesEvenAChangeThatCouldRun() {
        XCTAssertEqual(decide(.read, .window("@1"), agents: [agent("%1", unread: true)], busy: true), .refused(.busy))
        XCTAssertEqual(decide(.read, .topic("topic"), agents: [], busy: true), .refused(.busy))
    }

    func testWithoutTmuxOnlyATopicMarkCanChange() {
        XCTAssertEqual(decide(.read, .window("@1"), agents: [agent("%1", unread: true)], writable: false), .refused(.disconnected))
        XCTAssertEqual(decide(.unread, .topic("topic"), agents: [], writable: false),
                       .change(TopicReadChange(topicIDs: ["topic"]), hiddenUnreadPanes: 0))
        var unread = topic
        unread.isUnread = true
        XCTAssertEqual(ReadPlan.decide(.read, in: .topic("topic"), records: [unread], agents: [], windows: [], busy: false, agentsWritable: false),
                       .change(TopicReadChange(topicIDs: ["topic"]), hiddenUnreadPanes: 0), "Mark Read of an Unread Topic needs no tmux")
    }

    /// Each row of a search and each Command names one place, and a Read change writes only the Agents in it.
    func testEachPlaceChangesOnlyTheAgentsInIt() {
        func agent(_ pane: String, window: String, session: String, _ status: AgentStatus, unread: Bool) -> Agent {
            Agent(paneID: pane, kind: .claude, status: status, unread: unread, windowID: window, sessionID: session,
                  sessionName: session, windowIndex: 0, windowTitle: "Agent", label: "Agent")
        }
        // The Topic has Session $1 with Windows @1 and @2, and Session $2 with Window @3. Session $3 is in No Topic.
        let windows: [TmuxWindow] = [.fixture(id: "@1", sessionID: "$1", topicID: "topic"), .fixture(id: "@2", sessionID: "$1", topicID: "topic"),
                                     .fixture(id: "@3", sessionID: "$2", topicID: "topic"), .fixture(id: "@4", sessionID: "$3")]
        func panes(_ change: ReadChange, _ place: ReadPlan.Place, _ agents: [Agent]) -> Set<String> {
            Set(ReadPlan.changes(change, in: place, records: [topic], agents: agents, windows: windows).paneIDs.map(\.rawValue))
        }
        let unread = [agent("%1", window: "@1", session: "$1", .done, unread: true), agent("%2", window: "@2", session: "$1", .failed, unread: true),
                      agent("%3", window: "@3", session: "$2", .blocked, unread: true), agent("%4", window: "@4", session: "$3", .done, unread: true)]
        XCTAssertEqual(panes(.read, .pane("%1"), unread), ["%1"])
        XCTAssertEqual(panes(.read, .window("@1"), unread), ["%1"], "a Window leaves the other Window of its Session")
        XCTAssertEqual(panes(.read, .session("$1"), unread), ["%1", "%2"], "a Session leaves the other Session of its Topic")
        XCTAssertEqual(panes(.read, .topic("topic"), unread), ["%1", "%2", "%3"], "a Topic leaves the No Topic Session")
        XCTAssertEqual(panes(.read, .environment, unread), ["%1", "%2", "%3", "%4"])

        let read = [agent("%1", window: "@1", session: "$1", .blocked, unread: false), agent("%2", window: "@2", session: "$1", .working, unread: false),
                    agent("%3", window: "@3", session: "$2", .failed, unread: false), agent("%4", window: "@4", session: "$3", .done, unread: false)]
        XCTAssertEqual(panes(.unread, .pane("%1"), read), ["%1"])
        XCTAssertEqual(panes(.unread, .window("@1"), read), ["%1"])
        XCTAssertEqual(panes(.unread, .session("$1"), read), ["%1"], "a working Agent does not become Unread")
        XCTAssertEqual(panes(.unread, .topic("topic"), read), ["%1", "%3"])
        XCTAssertEqual(panes(.unread, .environment, read), ["%1", "%3", "%4"])
    }

    func testAKnownTopicAlwaysTakesTheChange() {
        XCTAssertEqual(decide(.read, .topic("topic"), agents: [agent("%1", unread: false)]),
                       .change(TopicReadChange(), hiddenUnreadPanes: 0))
        XCTAssertEqual(decide(.read, .topic("gone"), agents: []), .refused(.nothingToChange))
    }
}
