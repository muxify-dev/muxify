import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// New Window in… opens a Window in a folder of the Active Topic, in the Topic's Session for that folder (ADR 0128).
@MainActor
final class NewWindowInTests: XCTestCase {
    private struct Fixture {
        let app: AppHarness
        let gs: String, client: String
        /// The folders of the two Sessions, which exist: a request for a folder that is gone fails.
        let gsFolder: String, clientFolder: String
    }

    private func folder(_ name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("new-window-in-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return url.path
    }

    /// The Topic `fix` with two Sessions, `gs/fix` in /work/gs and `client/fix` in /work/client.
    private func twoFolders() async throws -> Fixture {
        let app = try AppHarness(self, topics: [AppHarness.topic("fix", order: 0)])
        var windows: [String] = []
        let gsFolder = try folder("gs"), clientFolder = try folder("client")
        for (name, path) in [("gs/fix", gsFolder), ("client/fix", clientFolder)] {
            let session = app.tmux.newSession(name, path: path)
            try app.tmux.setOption(session, "@muxify_topic", "fix")
            windows.append(try XCTUnwrap(app.tmux.windows.first { $0.sessionID == session }).id)
        }
        try await app.show(windows[0])
        try await app.recordsRead()
        await app.until("the store did not read both Windows") { app.store.windows.count == 2 }
        return Fixture(app: app, gs: windows[0], client: windows[1], gsFolder: gsFolder, clientFolder: clientFolder)
    }

    func testTheCommandIsOfferedForAnOpenTopicAndOpensItsFolders() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        XCTAssertTrue(app.palette.offers("New Window in…"))
        app.palette.run("New Window in…")
        XCTAssertEqual(app.palette.breadcrumb, "fix › New Window in")
        let home = Folder.local(NSHomeDirectory()).real
        XCTAssertEqual(app.palette.rowIDs, [Folder.local(fixture.gsFolder).real, Folder.local(fixture.clientFolder).real, home], "the Topic's folders in card order, then the home folder")
    }

    func testTheCommandIsNotOfferedWithoutAnOpenTopic() async throws {
        let app = try AppHarness(self)
        try await app.show(try app.session("plain"))
        XCTAssertFalse(app.palette.offers("New Window in…"))
    }

    func testTheCommandIsHiddenOnAHostWithoutTopicWindows() async throws {
        let app = try await twoFolders().app
        XCTAssertTrue(app.palette.offers("New Window in…"))
        app.link.features.remove(.topicWindows)
        XCTAssertFalse(app.palette.offers("New Window in…"), "a Host Server that did not declare topic-windows would open the Window in the current Session")
        app.store.perform(.newWindowIn)
        XCTAssertFalse(app.palette.isOpen, "the keybind opened the Command's step")
    }

    func testAFolderOfTheTopicOpensAWindowInItsSessionAndShowsIt() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        let sessionsBefore = Set(app.store.windows.map(\.sessionID))
        app.palette.run("New Window in…")
        app.palette.press(Folder.local(fixture.clientFolder).real)
        let request = await app.sent(1)
        XCTAssertEqual(request, EnvironmentRequest(.newWindow(command: nil, directory: fixture.clientFolder), target: .topic(.id("fix"))))
        XCTAssertFalse(app.palette.isOpen, "the palette stayed open after the Window opened")
        await app.until("the new Window is not in the client Session") {
            app.store.windows.filter { $0.sessionName == "client/fix" }.count == 2
        }
        XCTAssertEqual(Set(app.store.windows.map(\.sessionID)), sessionsBefore, "a Session was added for a folder the Topic has")
        let shown = try XCTUnwrap(app.store.selectedWindow)
        XCTAssertEqual(shown.sessionName, "client/fix", "the App Window did not show the new Window")
        XCTAssertNotEqual(shown.id, fixture.client)
    }

    func testAFolderThatTheTopicLacksAddsASessionWhoseFirstWindowIsTheNewOne() async throws {
        let app = try await twoFolders().app
        app.palette.run("New Window in…")
        app.palette.press(Folder.local(NSHomeDirectory()).real)
        let request = await app.sent(1)
        XCTAssertEqual(request, EnvironmentRequest(.newWindow(command: nil, directory: NSHomeDirectory()), target: .topic(.id("fix"))))
        XCTAssertEqual(app.alerts, [])
        await app.until("no third Session joined the Topic") {
            Set(app.store.windows.filter { $0.topicID == "fix" }.map(\.sessionID)).count == 3
        }
        XCTAssertEqual(app.store.windows.filter { $0.topicID == "fix" }.count, 3, "the new Session has more than its first Window")
    }

    func testNewWorktreeOnAFolderGoesToTheStartStepAndAddsTheSessionOnTheWorktree() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        let alpha = SessionPath(path: "/work/alpha", name: "alpha", layout: .plainRepository([Worktree(path: "/work/alpha", branch: "main")]))
        let choice = SessionChoice(sessionPath: alpha, worktree: alpha.layout.worktrees[0])
        let topic = try XCTUnwrap(app.store.records.first { $0.id == "fix" })
        app.store.palette.begin(.newWindowIn(topic))
        app.store.palette.newWorktree = true
        app.store.palette.accept(.sessionPath(choice))
        guard case .worktreeStart? = app.store.palette.flow else { return XCTFail("New Worktree did not go on to the start step") }
        XCTAssertEqual(app.palette.breadcrumb, "fix › New Window in › alpha › New Worktree from")
        app.store.palette.accept(.worktreeStart(.head))
        let request = await app.sent(1)
        XCTAssertEqual(request, EnvironmentRequest(.addSession(sessionPath: "/work/alpha",
                                                               workingCopy: choice.workingCopy(newWorktree: true, start: .head), name: "alpha"),
                                                   target: .topic(.id("fix"))))
    }

    func testATopicRowOffersNewWindowInAsAnAction() async throws {
        let app = try await twoFolders().app
        app.palette.open(.goTo, query: "fix")
        app.palette.act("New Window in…", on: "topic-fix")
        XCTAssertEqual(app.palette.breadcrumb, "fix › New Window in")
    }
}
