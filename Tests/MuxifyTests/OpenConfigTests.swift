import XCTest
@testable import MuxifyCore

/// A Command's name ends with "…" when it asks something first, and the user can open the Config of each shown machine
/// (ADR 0154).
@MainActor
final class OpenConfigTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")
    private let path = "/home/user/.config/muxify/config.yaml"
    private var presented: [ModalAlert.Request] = []

    override func setUp() async throws {
        let present = ModalAlert.present
        ModalAlert.present = { [unowned self] request in
            presented.append(request)
            return 0
        }
        addTeardownBlock { @MainActor in ModalAlert.present = present }
    }

    private func config(_ text: String?) -> HostConfig { HostConfig(path: path, home: "/home/user", text: text) }

    /// The App Window on this Mac in Topic `a`, with Hetzner and its card `b` shown beside it.
    private func twoEnvironments(config localConfig: String = "", hostConfig: String? = "ui:\n  header_height: 30\n",
                                 hostSession: Bool = true) async throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self, config: localConfig, topics: [AppHarness.topic("a", order: 1)])
        try await app.show(app.session("a", topic: "a"))
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)], onThisMac: false)
        if hostSession { try other.tmux.setOption(other.tmux.newSession("b"), "@muxify_topic", "b") }
        other.link.serve(config: config(hostConfig))
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card: \(app.board)") { app.board.contains("b on Hetzner") }
        await app.until("Hetzner's Config or Sessions were not read") {
            guard let shown = app.store.shownEnvironments.first else { return false }
            return shown.configPath != nil && !shown.awaitsSessions && shown.windows.isEmpty != hostSession
        }
        return (app, other)
    }

    /// The Windows that a request made to run an editor on the Host's Config.
    private func editorWindows(_ link: FakeEnvironmentLink) -> [String] {
        var editors: [String] = []
        for command in link.commands {
            if case .newWindow(_, _, _, let run) = command, run.contains(path) { editors.append(run) }
        }
        return editors
    }

    private func openConfigOn(_ app: AppHarness, _ machine: String) {
        app.palette.run("Open Config on…")
        app.palette.press("config-" + machine)
    }

    // MARK: The names

    func testACommandNameEndsWithAnEllipsisExactlyWhenItOpensAStep() {
        for command in PaletteCommand.allCases {
            XCTAssertEqual(command.opensStep, command.rawValue.hasSuffix("…"), "\(command): “\(command.rawValue)”")
        }
    }

    func testSearchFindsAStepCommandWithAndWithoutItsEllipsis() {
        let catalog = PaletteCatalog(windows: [], agents: [], now: Date(), commands: PaletteCommand.allCases, commandRuns: [:])
        for command in PaletteCommand.allCases where command.opensStep {
            for query in [command.rawValue, command.rawValue.replacingOccurrences(of: "…", with: "")] {
                let titles = catalog.list([.commands], query: query, rules: .standard).rows.map(\.title.text)
                XCTAssertTrue(titles.contains(command.rawValue), "“\(query)” lists \(titles)")
            }
        }
    }

    // MARK: Open Config on…

    func testOpenConfigOnShowsOnlyWhileMoreThanOneMachineIsShown() async throws {
        let (app, _) = try await twoEnvironments()
        XCTAssertTrue(app.palette.offers("Open Config on…"))
        app.hide(hetzner)
        await app.until("Hetzner is still shown") { app.store.paletteMachines.count == 1 }
        XCTAssertFalse(app.palette.offers("Open Config on…"))
    }

    func testOpenConfigOnListsEveryShownMachine() async throws {
        let (app, _) = try await twoEnvironments()
        app.palette.run("Open Config on…")
        XCTAssertEqual(app.palette.rows.map(\.title.text), ["Local", "Hetzner"])
        XCTAssertEqual(app.palette.breadcrumb, "Open Config on")
        XCTAssertEqual(app.store.palette.machineButtons.count, 0)
    }

    func testOpenConfigOnLocalOpensThisMacsFile() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Local")
        XCTAssertEqual(app.editedFiles, [app.configPath])
        XCTAssertEqual(editorWindows(other.link), [])
        XCTAssertFalse(app.palette.isOpen)
    }

    func testOpenConfigOnAHostRunsItsEditorInANewWindowAndGoesThere() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Hetzner")
        await app.until("the App Window did not go to Hetzner's new Window") {
            app.store.activeEnvironment == self.hetzner && other.tmux.windows.count == 2
                && app.store.selectedWindowID == other.tmux.windows.last?.id
        }
        XCTAssertEqual(editorWindows(other.link).count, 1)
        XCTAssertEqual(app.editedFiles, [])
        XCTAssertEqual(presented, [])
        XCTAssertEqual(app.alerts, [])
    }

    func testOpenConfigOnAHostWithNoConfigOffersLocals() async throws {
        let (app, other) = try await twoEnvironments(hostConfig: nil)
        openConfigOn(app, "Hetzner")
        XCTAssertEqual(presented.map(\.title), ["Hetzner has no Muxify Config"])
        XCTAssertEqual(presented.first?.text.contains(".config/muxify/config.yaml"), true)
        XCTAssertEqual(app.editedFiles, [app.configPath], "the first button is Open Local Config")
        XCTAssertEqual(editorWindows(other.link), [])
        XCTAssertNil(app.store.activeEnvironment)
    }

    func testOpenConfigOnAHostWithNoSessionSaysSo() async throws {
        let (app, other) = try await twoEnvironments(hostSession: false)
        openConfigOn(app, "Hetzner")
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: Hetzner has no tmux Session for the editor's Window. "
            + "Start a Session there first."])
        XCTAssertEqual(editorWindows(other.link), [])
        XCTAssertNil(app.store.activeEnvironment)
    }

    func testOpenConfigOnAHostThatRefusesTheWindowSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        other.link.interceptsView = { _ in throw TmuxError.failed(status: 1, stderr: "create window failed") }
        openConfigOn(app, "Hetzner")
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: Hetzner did not open a new Window."])
        XCTAssertNil(app.store.activeEnvironment)
    }

    func testOpenConfigOnTheHostOfTheAppWindowThatRefusesTheWindowSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Hetzner")
        await app.until("the App Window did not go to Hetzner") {
            app.store.activeEnvironment == self.hetzner && app.store.selectedWindowID == other.tmux.windows.last?.id
        }
        other.link.interceptsView = { _ in throw TmuxError.failed(status: 1, stderr: "create window failed") }
        openConfigOn(app, "Hetzner")
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: Hetzner did not open a new Window."])
    }

    func testOpenConfigOnAHostWhoseEditorClosesAtOnceStaysAndSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        other.link.interceptsView = { command in
            if case .activePane(let window) = command { try other.tmux.killWindow(window) }
        }
        openConfigOn(app, "Hetzner")
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: The editor on Hetzner closed at once. "
            + "Check $VISUAL and $EDITOR there."])
        XCTAssertNil(app.store.activeEnvironment)
    }

    /// The App Window on Hetzner, at the editor of its Config.
    private func goToHetznersConfig(_ app: AppHarness, _ other: OtherEnvironment) async {
        openConfigOn(app, "Hetzner")
        await app.until("the App Window did not go to Hetzner") {
            app.store.activeEnvironment == self.hetzner && app.store.selectedWindowID == other.tmux.windows.last?.id
        }
    }

    func testAnEditorThatClosesAtOnceOnTheHostOfTheAppWindowSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        await goToHetznersConfig(app, other)
        let before = app.store.selectedWindowID
        other.link.interceptsView = { command in
            if case .activePane(let window) = command, window != before { try other.tmux.killWindow(window) }
        }
        openConfigOn(app, "Hetzner")
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: The editor on Hetzner closed at once. "
            + "Check $VISUAL and $EDITOR there."])
        XCTAssertEqual(app.store.selectedWindowID, before)
    }

    func testAMoveOnTheHostWhileItOpensTheEditorWins() async throws {
        let (app, other) = try await twoEnvironments()
        await goToHetznersConfig(app, other)
        let first = try XCTUnwrap(other.tmux.windows.first?.id)
        let gate = AsyncStream<Void>.makeStream()
        other.link.interceptsView = { command in
            if case .newWindow = command { for await _ in gate.stream { break } }
        }
        openConfigOn(app, "Hetzner")
        await app.until("the Host was not asked") { self.editorWindows(other.link).count == 2 }
        app.store.select(try XCTUnwrap(app.store.windows.first { $0.id == first }))
        await app.until("the App Window did not move") { app.store.selectedWindowID == first }
        gate.continuation.yield()
        await app.until("no Pill") { app.store.pills.shown != nil }
        XCTAssertEqual(app.store.selectedWindowID, first)
    }

    func testOpenConfigOnTheOnlyShownHostThatIsNotConnectedSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        await goToHetznersConfig(app, other)
        app.hide(nil)
        await app.until("Local is still shown") { app.store.paletteMachines.count == 1 }
        other.link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Permission denied (publickey).")))
        await app.until("Hetzner is still connected") { app.store.paletteMachines.first?.environment.state.isLive == false }
        app.store.openConfig()
        XCTAssertEqual(app.alerts.count, 1, "\(app.alerts)")
        XCTAssertEqual(app.alerts.first?.hasPrefix("Could not open the Config of Hetzner: "), true, "\(app.alerts)")
        XCTAssertEqual(editorWindows(other.link).count, 1)
    }

    func testAMoveWhileTheHostOpensTheEditorWins() async throws {
        let (app, other) = try await twoEnvironments()
        let second = try app.session("c")
        let gate = AsyncStream<Void>.makeStream()
        other.link.interceptsView = { command in
            if case .newWindow = command { for await _ in gate.stream { break } }
        }
        openConfigOn(app, "Hetzner")
        await app.until("the Host was not asked") { !self.editorWindows(other.link).isEmpty }
        try await app.show(second)
        gate.continuation.yield()
        await app.until("no Pill") { app.store.pills.shown != nil }
        XCTAssertEqual(app.store.pills.shown?.title, "Opened the Config of Hetzner")
        XCTAssertNil(app.store.activeEnvironment)
        XCTAssertEqual(app.store.selectedWindowID, second)
    }

    /// `VISUAL="code --wait"` is a program with an argument.
    func testTheHostsEditorCanHaveArguments() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Hetzner")
        await app.until("no editor") { !self.editorWindows(other.link).isEmpty }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try XCTUnwrap(editorWindows(other.link).first)]
        process.environment = ["PATH": "/usr/bin:/bin", "VISUAL": "echo --wait"]
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "--wait \(path)\n")
    }

    func testOpenConfigOnCannotChooseASessionsOnlyHostWhoseConfigWasNotRead() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.show(app.session("a", topic: "a"))
        let other = try app.environment(hetzner, topics: [], onThisMac: false)
        app.show(hetzner, link: other.link)
        other.link.serverCannotRun(.noAnswer)
        await app.until("Hetzner is not Sessions-only") {
            if case .sessionsOnly? = app.store.paletteMachines.last?.environment.state { return true }
            return false
        }
        app.palette.run("Open Config on…")
        XCTAssertEqual(app.palette.rows.first { $0.id == "config-Hetzner" }?.pick.reason,
                       "Go to Hetzner first: Muxify has not read its Config.")
    }

    func testOpenConfigOnCannotChooseAMachineThatIsNotConnected() async throws {
        let (app, other) = try await twoEnvironments()
        other.link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Permission denied (publickey).")))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
        app.palette.run("Open Config on…")
        let row = app.palette.rows.first { $0.id == "config-Hetzner" }
        XCTAssertNotNil(row?.pick.reason, "\(app.palette.rows)")
        XCTAssertNil(row?.pick.payload)
    }

    // MARK: Open Config

    func testOpenConfigOpensLocalsWhileTheAppWindowIsOnAHostBesideIt() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Hetzner")
        await app.until("the App Window did not go to Hetzner") {
            app.store.activeEnvironment == self.hetzner && app.store.selectedWindowID == other.tmux.windows.last?.id
        }
        app.palette.run("Open Config")
        XCTAssertEqual(app.editedFiles, [app.configPath])
        XCTAssertEqual(editorWindows(other.link).count, 1, "Open Config made a Window on the Host")
    }

    func testOpenConfigWithOnlyAHostShownOpensThatHosts() async throws {
        let (app, other) = try await twoEnvironments()
        openConfigOn(app, "Hetzner")
        await app.until("the App Window did not go to Hetzner") {
            app.store.activeEnvironment == self.hetzner && app.store.selectedWindowID == other.tmux.windows.last?.id
        }
        app.hide(nil)
        await app.until("Local is still shown") { app.store.paletteMachines.count == 1 }
        app.palette.run("Open Config")
        await app.until("Hetzner's editor did not open again") { self.editorWindows(other.link).count == 2 }
        XCTAssertEqual(app.editedFiles, [])
    }

    func testOpenConfigOnTheOnlyShownHostWithNoSessionLeftSaysSo() async throws {
        let (app, other) = try await twoEnvironments()
        let card = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("b") { return card }
            return nil
        }.first)
        app.store.go(to: card)
        await app.until("the App Window did not go to Hetzner") { app.store.activeEnvironment == self.hetzner }
        app.hide(nil)
        await app.until("Local is still shown") { app.store.paletteMachines.count == 1 && app.store.remoteConfig != nil }
        other.tmux.killServer()
        app.store.refresh()
        await app.until("Hetzner still lists a Window") { app.store.windows.isEmpty }
        app.palette.run("Open Config")
        XCTAssertEqual(app.alerts, ["Could not open the Config of Hetzner: Hetzner has no tmux Session for the editor's Window. "
            + "Start a Session there first."])
        XCTAssertEqual(editorWindows(other.link), [])
    }
}
