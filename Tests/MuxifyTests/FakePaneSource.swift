import XCTest
@testable import MuxifyCore

/// A `PaneSource` that a test drives: it sends the events, and reads what was asked of the source.
@MainActor
final class FakePaneSource: PaneSource {
    var limits: PaneSourceLimits = []
    var onMasterReady: () -> Void = {}
    var onReconnect: () -> Void = {}
    var onEvent: (PaneSourceEvent) -> Void = { _ in }
    let name = "Fake"
    var onRecord: (PaneID, PaneRecorder.Event) -> Void = { _, _ in }
    var text: Result<String, PaneRecordingError> = .success("")
    var clientName: String? = "client-1"
    var programsMayCopy = false
    var gaveAllLines = true
    var screenClient: ScreenClient?
    /// What was asked of the source, in order, without the sizes.
    private(set) var asked: [String] = []
    private(set) var sizes: [(window: WindowID?, columns: Int, rows: Int)] = []
    private(set) var sent: [(input: PaneInput, pane: PaneID)] = []
    private(set) var held: [PaneInput]?

    func beginSwitch(to window: WindowID?) { held = [] }
    func sendDuringSwitch(_ input: PaneInput) {
        if case .mouse = input { return }
        held?.append(input)
    }
    func finishSwitch(on pane: PaneID) {
        let inputs = held ?? []
        held = nil
        for input in inputs { send(input, to: pane) }
    }
    func cancelSwitch() { held = nil }

    func show(_ window: WindowID?, columns: Int, rows: Int) { sizes.append((window, columns, rows)) }
    func send(_ input: PaneInput, to pane: PaneID) {
        if held != nil { return sendDuringSwitch(input) }
        sent.append((input, pane))
    }
    func split(_ command: ViewCommand) async throws -> String {
        asked.append("split")
        return ""
    }
    func select(_ pane: PaneID) { asked.append("select \(pane.rawValue)") }
    func resize(_ pane: PaneID, columns: Int?, rows: Int?) {
        asked.append("resize \(pane.rawValue) \(columns.map { "-x \($0)" } ?? "")\(rows.map { "-y \($0)" } ?? "")")
    }
    func gaveAllLines(of pane: PaneID, _ answer: @escaping (Bool) -> Void) { answer(gaveAllLines) }
    func readText(of pane: PaneID, _ answer: @escaping (Result<String, PaneRecordingError>) -> Void) { answer(text) }
    func openScreen(for command: String) -> ScreenClient? { screenClient }
    func screenClosed() {}
    func checkScreen() {}
    func didWake() { asked.append("wake") }
    func tryNow() { asked.append("retry") }
    func check() { asked.append("check") }
    func close() { asked.append("close") }
}
