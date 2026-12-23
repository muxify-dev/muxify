import AppKit
import XCTest
@testable import MuxifyCore

/// Sessions mode lists the Sessions of every shown Environment as one list (ADR 0143).
@MainActor
final class SessionsOneListStoreTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")

    /// The App Window on this Mac in Sessions mode, with Sessions a (activity 10) and c (30), and Hetzner shown beside it
    /// with b (20) and d (5).
    private func twoEnvironments() async throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self)
        let a = try app.session("a")
        try app.session("c")
        try app.tmux.touchSession("a", at: 10)
        try app.tmux.touchSession("c", at: 30)
        try await app.show(a)
        app.store.sidebarMode = .sessions
        let other = try app.environment(hetzner, topics: [], onThisMac: false)
        other.tmux.newSession("b")
        other.tmux.newSession("d")
        try other.tmux.touchSession("b", at: 20)
        try other.tmux.touchSession("d", at: 5)
        app.show(hetzner, link: other.link)
        await app.until("the list did not show Hetzner's Sessions: \(list(of: app))") { list(of: app).count == 4 }
        return (app, other)
    }

    /// Each card of Sessions mode as its Session's name and Environment, whichever Environment the Location is on.
    private func list(of app: AppHarness) -> [String] {
        app.store.sessionsList.map { item in
            switch item {
            case .session(let session): session.name + "@" + app.store.environmentName
            case .environmentSession(let session): session.name + "@" + session.environment.name
            }
        }
    }

    private func session(_ name: String, of app: AppHarness, file: StaticString = #filePath, line: UInt = #line) throws -> EnvironmentSession {
        try XCTUnwrap(app.store.sessionsList.lazy.compactMap { item -> EnvironmentSession? in
            if case .environmentSession(let session) = item, session.name == name { return session }
            return nil
        }.first, "no card of \(name): \(list(of: app))", file: file, line: line)
    }

    /// The Session that the App Window's Terminal shows on `tmux`.
    private func terminalSession(on tmux: FakeTmux, of app: AppHarness) -> String? {
        guard let tty = app.store.terminal?.ttyName else { return nil }
        return tmux.clients.first { $0.tty == tty && !$0.isControl }.flatMap { client in
            tmux.windows.first { $0.sessionID == client.sessionID }?.sessionName
        }
    }

    func testWithOneEnvironmentShownSessionsModeListsItsSessionsInTmuxOrder() async throws {
        let app = try AppHarness(self)
        let a = try app.session("a")
        try app.session("c")
        try app.tmux.touchSession("c", at: 30)
        try await app.show(a)
        app.store.sidebarMode = .sessions
        XCTAssertEqual(list(of: app), ["a@Local", "c@Local"], "the order of today: tmux's, not by activity")
        XCTAssertNil(app.store.sessionCardState(app.store.sessions[0], showsAllRows: false).environment, "no card names Local")
    }

    func testWithSeveralShownSessionsModeListsTheSessionsOfEveryEnvironmentByActivityEachWithItsHost() async throws {
        let (app, _) = try await twoEnvironments()
        XCTAssertEqual(list(of: app), ["c@Local", "b@Hetzner", "a@Local", "d@Hetzner"])
        XCTAssertEqual(try session("b", of: app).environment.shownName, "Hetzner", "a Host's Session shows its Host's name")
        let own = try XCTUnwrap(app.store.sessions.first { $0.name == "a" })
        let local = try XCTUnwrap(app.store.sessionCardState(own, showsAllRows: false).environment)
        XCTAssertNil(local.shownName, "a Local Session shows no name")
        XCTAssertEqual(local.spoken, ", on Local", "VoiceOver names Local")
    }

    func testTheOrderStaysWhileOnScreenAndSettlesWhenTheListComesOnScreenAgain() async throws {
        let (app, other) = try await twoEnvironments()
        try app.tmux.touchSession("a", at: 100)
        other.tmux.newSession("e")
        try other.tmux.touchSession("e", at: 200)
        await app.until("Hetzner's new Session did not come: \(list(of: app))") { list(of: app).count == 5 }
        await app.until("a's activity did not come") { app.store.windowsWithActivity.contains { $0.sessionName == "a" && $0.sessionActivity == 100 } }
        XCTAssertEqual(list(of: app), ["c@Local", "b@Hetzner", "a@Local", "d@Hetzner", "e@Hetzner"],
                       "a keeps its place, and the new e goes at the end")

        app.store.sidebarMode = .board
        app.store.sidebarMode = .sessions
        XCTAssertEqual(list(of: app), ["e@Hetzner", "a@Local", "c@Local", "b@Hetzner", "d@Hetzner"], "the list settles by activity")

        try other.tmux.touchSession("d", at: 300)
        await app.until("d's activity did not come") {
            app.store.shownEnvironments.contains { $0.windowsWithActivity.contains { $0.sessionName == "d" && $0.sessionActivity == 300 } }
        }
        XCTAssertEqual(list(of: app).last, "d@Hetzner", "d keeps its place while the list is on screen")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(list(of: app).first, "d@Hetzner", "coming back to Muxify settles the list")
    }

    /// tmux moves `session_activity` each second while a Client types in a Session. That builds no Board, in this
    /// Environment or in a shown one, and the list still settles by the new activity.
    func testTypingInASessionBuildsNoBoardAndTheListSettlesByTheNewActivity() async throws {
        let (app, other) = try await twoEnvironments()
        let windows = (app.store.windows, app.store.shownEnvironments.map(\.windows))
        var changed = false
        withObservationTracking { _ = app.store.board } onChange: { changed = true }

        try app.tmux.touchSession("a", at: 100)
        try other.tmux.touchSession("d", at: 300)
        await app.until("the activity did not come") {
            app.store.windowsWithActivity.contains { $0.sessionName == "a" && $0.sessionActivity == 100 }
                && app.store.shownEnvironments.contains { $0.windowsWithActivity.contains { $0.sessionName == "d" && $0.sessionActivity == 300 } }
        }
        XCTAssertFalse(changed, "typing in a Session built the Board again")
        XCTAssertEqual(app.store.windows, windows.0, "typing changed the Windows")
        XCTAssertEqual(app.store.shownEnvironments.map(\.windows), windows.1, "typing changed the shown Environment's Windows")

        app.store.sidebarMode = .board
        app.store.sidebarMode = .sessions
        XCTAssertEqual(list(of: app), ["d@Hetzner", "a@Local", "c@Local", "b@Hetzner"], "the list settles by the new activity")
    }

    func testAPressOnAnotherEnvironmentsSessionGoesThereInTheSameWindowAndTheListKeepsItsOrder() async throws {
        let (app, other) = try await twoEnvironments()
        let before = list(of: app)

        app.store.go(to: try session("d", of: app))
        await app.until("the Terminal did not go to Hetzner's d: \(String(describing: terminalSession(on: other.tmux, of: app)))") {
            self.terminalSession(on: other.tmux, of: app) == "d"
        }
        XCTAssertEqual(app.store.activeEnvironment, hetzner, "the Location's Environment is Hetzner")
        await app.until("the visit lost a Session: \(list(of: app))") { list(of: app).count == 4 }
        XCTAssertEqual(list(of: app), before, "the list keeps its order across the visit")
        XCTAssertEqual(try session("a", of: app).environment.shownName, nil, "Local's Sessions are plain")
    }

    func testACardKeyInSessionsModeFollowsTheListAndReachesAnotherEnvironmentsSession() async throws {
        let (app, other) = try await twoEnvironments()
        let b = try session("b", of: app)
        XCTAssertEqual(app.store.quickSwitchTargets.cards, app.store.sessionsList.map(\.quickSwitchTarget))
        XCTAssertEqual(app.store.quickSwitchTargets.target(for: .card(2)), .environmentSession(b.id))

        app.store.quickSwitch(.card(2))
        await app.until("⌃2 did not go to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
    }
}
