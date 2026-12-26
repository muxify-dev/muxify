import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What the App Window does when the Terminal's tmux Client exits with its server: it closes after the last Session
/// ended, and stays open after a kill-server. Native Panes cannot tell the two apart, so there it always stays open.
@MainActor
final class ClientExitTests: XCTestCase {
    /// How native Panes' source says that tmux ended its Client: the same after a kill-server and after the last
    /// Session's end.
    private static let cleanEnd = AttachmentEnd(exitStatus: 0, failureMessage: "", shouldReconnect: false, closedSnapshot: nil)
    /// How many times the store closed the App Window.
    private var closes = 0
    /// The App Window, kept for the whole test: the store reads on in jobs that hold it weakly.
    private var app: AppHarness!

    /// The Terminal's Client shows a Session. A read taken while the server stops lists it running with no Session left,
    /// as a read can while kill-server runs. Then the server stops, and the Client exits with `status`.
    private func stopServer(clientExitStatus status: Int? = nil, nativePanes: Bool = false, over closedSnapshot: TmuxSnapshot? = nil) async throws {
        app = try AppHarness(self)
        let app = app!
        app.store.onCloseAppWindow = { [unowned self] in closes += 1 }
        try await app.show(app.session("base"))
        // A read that finds the Client marks it, and the store keeps the Client's Session from that read.
        await app.until("no read found the Terminal's Client") {
            app.tmux.ownClientTTY != nil && app.tmux.ownClientTTY == app.store.terminal?.ttyName
        }
        let serverID = try XCTUnwrap(app.tmux.serverID)
        app.tmux.load(TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: true, serverID: serverID))
        await app.until("the store did not read the server with no Session") {
            app.store.windows.isEmpty && app.store.serverRunning
        }
        app.tmux.killServer()
        await app.until("the store did not see the server stop") { !app.store.serverRunning }
        let terminal = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        app.link.localClientExitStatus = status
        if let closedSnapshot {
            app.link.attachmentEnd = Self.cleanEnd
            app.link.closedSnapshot = closedSnapshot
        }
        terminal.exit(nativePanes ? Self.cleanEnd : nil)
        app.store.terminalClosed(terminal)
        XCTAssertNil(app.store.terminal, "the store kept the Terminal whose Client exited")
    }

    func testTheAppWindowStaysOpenAfterAKillServerThatAReadSawWithNoSessionLeft() async throws {
        try await stopServer(clientExitStatus: 1)
        // absence: the read after the Client's exit closes nothing.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(closes, 0, "Muxify closed the App Window after a kill-server, as after the last Session")
    }

    func testWithNativePanesTheAppWindowStaysOpenWhenTheServerIsGone() async throws {
        try await stopServer(nativePanes: true)
        // absence: the read after the Client's exit closes nothing.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(closes, 0, "Muxify closed the App Window after a kill-server")
    }

    func testWithNativePanesOverSSHTheAppWindowStaysOpenWhenTheServerIsGone() async throws {
        let gone = TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: false)
        try await stopServer(nativePanes: true, over: gone)
        XCTAssertEqual(closes, 0, "Muxify closed the App Window after a kill-server")
        XCTAssertEqual(app.store.terminalMessage, "The tmux server ended.")
    }

    func testTheAppWindowClosesAfterTheLastSessionEndedAndTheClientExitedWithZero() async throws {
        try await stopServer(clientExitStatus: 0)
        await eventually("the App Window did not close after the last Session ended") { self.closes == 1 }
    }
}
