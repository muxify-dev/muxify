import XCTest
@testable import MuxifyCore

/// A `PaneSource` that a test drives: it sends the events, and reads what was asked of the source.
@MainActor
final class FakePaneSource: PaneSource {
    var limits: PaneSourceLimits = []
    var onEvent: (PaneSourceEvent) -> Void = { _ in }
    var clientName: String? = "client-1"
    var programsMayCopy = false
    var gaveAllLines = true
    /// The server whose Client a `FakeTerminal` attaches, and whether it marks that Client, as a Host's source does.
    var tmux: FakeTmux?
    var marksClient = false
    /// What was asked of the source, in order, without the sizes.
    private(set) var asked: [String] = []
    private(set) var sizes: [(window: WindowID?, columns: Int, rows: Int)] = []
    private(set) var sent: [(input: PaneInput, pane: PaneID)] = []

    func show(_ window: WindowID?, columns: Int, rows: Int) { sizes.append((window, columns, rows)) }
    func send(_ input: PaneInput, to pane: PaneID) { sent.append((input, pane)) }
    func select(_ pane: PaneID) { asked.append("select \(pane.rawValue)") }
    func releaseHeld(_ pane: PaneID) { asked.append("release \(pane.rawValue)") }
    func dropHeld(_ pane: PaneID) { asked.append("drop \(pane.rawValue)") }
    func resize(_ pane: PaneID, columns: Int?, rows: Int?) {
        asked.append("resize \(pane.rawValue) \(columns.map { "-x \($0)" } ?? "")\(rows.map { "-y \($0)" } ?? "")")
    }
    func gaveAllLines(of pane: PaneID, _ answer: @escaping (Bool) -> Void) { answer(gaveAllLines) }
    func openScreen(for command: String) -> ScreenClient? { nil }
    func screenClosed() {}
    func checkScreen() {}
    func signInEnded() { asked.append("sign-in ended") }
    func close() { asked.append("close") }
}
