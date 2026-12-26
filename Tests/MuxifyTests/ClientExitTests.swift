import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What the App Window does when the Terminal's tmux Client ends with its server. A control client gets the same clean
/// end after a kill-server as after the last Session's end, so the App Window stays open.
@MainActor
final class ClientExitTests: XCTestCase {
    /// How many times the store closed the App Window.
    private var closes = 0
    /// The App Window, kept for the whole test: the store reads on in jobs that hold it weakly.
    private var app: AppHarness!

    /// The Terminal's Client shows a Session. A read taken while the server stops lists it running with no Session left,
    /// as a read can while kill-server runs. Then the server stops, and the Client ends. With `closedSnapshot`, the
    /// Environment is a Host, which reads that once its Client ended.
    private func stopServer(overSSH closedSnapshot: TmuxSnapshot? = nil) async throws {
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
        if let closedSnapshot {
            app.link.isOnThisMac = false
            app.link.closedSnapshot = closedSnapshot
        }
        terminal.exit()
        app.store.terminalClosed(terminal)
        XCTAssertNil(app.store.terminal, "the store kept the Terminal whose Client ended")
    }

    func testTheAppWindowStaysOpenWhenTheServerIsGone() async throws {
        try await stopServer()
        // absence: the read after the Client's end closes nothing.
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(closes, 0, "Muxify closed the App Window after a kill-server")
    }

    func testOverSSHTheAppWindowStaysOpenWhenTheServerIsGone() async throws {
        try await stopServer(overSSH: TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: false))
        XCTAssertEqual(closes, 0, "Muxify closed the App Window after a kill-server")
        XCTAssertEqual(app.store.terminalMessage, "The tmux server ended.")
    }
}
