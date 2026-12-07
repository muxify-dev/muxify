import XCTest


final class ExtensionCheckReportTests: XCTestCase {
    func testParsesEachState() {
        let report = ExtensionCheckReport(output: """
            claude: outdated (status hook, settings.json entries)
            codex: not installed
            opencode: current
            pi: failed (jq not found)
            other: not found
            """)
        XCTAssertEqual(report.agents.map(\.state), [
            .outdated(parts: ["status hook", "settings.json entries"]), .notInstalled, .current,
            .failed(reason: "jq not found"), .notFound,
        ])
        XCTAssertEqual(report.outdated.map(\.displayName), ["Claude Code"])
    }

    func testIgnoresLinesOfAnotherShape() {
        let report = ExtensionCheckReport(output: "  Trust the hooks.\nnoise\nclaude: surprising\npi: current\n")
        XCTAssertEqual(report.agents, [.init(agent: "pi", state: .current)])
    }

    func testOutdatedLinesChangeWithTheParts() {
        let one = ExtensionCheckReport(output: "claude: outdated (status hook)\npi: current")
        let two = ExtensionCheckReport(output: "claude: outdated (status hook, approval hook)")
        XCTAssertEqual(one.outdatedLines, "claude: outdated (status hook)")
        XCTAssertNotEqual(one.outdatedLines, two.outdatedLines)
    }
}

@MainActor
final class ExtensionsModelTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let name = "ExtensionsModelTests-" + UUID().uuidString
        defaults = UserDefaults(suiteName: name)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
    }

    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var output: String
        private var count = 0
        init(_ output: String) { self.output = output }
        var checks: Int { lock.withLock { count } }
        func set(_ text: String) { lock.withLock { output = text } }
        func next() -> ExtensionCheckReport {
            lock.withLock { count += 1; return ExtensionCheckReport(output: output) }
        }
    }

    private func model(_ answers: Answers, scheduler: VirtualScheduler? = nil,
                       runUpdate: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { _ in }) -> ExtensionsModel {
        ExtensionsModel(defaults: defaults, interval: 60, scheduler: scheduler ?? VirtualScheduler(), runCheck: { answers.next() }, runUpdate: runUpdate)
    }

    func testShowsWhenAnAgentIsOutdated() async {
        let model = model(Answers("claude: outdated (status hook)\npi: current"))
        XCTAssertFalse(model.showsButton)
        await model.check()?.value
        XCTAssertTrue(model.showsButton)
        XCTAssertEqual(model.outdated.map(\.agent), ["claude"])
    }

    func testHiddenWhenEveryAgentIsCurrentOrNotInstalled() async {
        let model = model(Answers("claude: current\ncodex: not installed\npi: not found"))
        await model.check()?.value
        XCTAssertFalse(model.showsButton)
    }

    func testNotNowHidesUntilTheOutdatedLinesChange() async {
        let answers = Answers("claude: outdated (status hook)")
        let model = model(answers)
        await model.check()?.value
        model.notNow()
        XCTAssertFalse(model.showsButton)
        await model.check()?.value
        XCTAssertFalse(model.showsButton, "the same lines stay hidden")
        answers.set("claude: outdated (status hook, approval hook)")
        await model.check()?.value
        XCTAssertTrue(model.showsButton)
    }

    func testNotNowSurvivesARelaunch() async {
        let answers = Answers("pi: outdated (extension)")
        let first = model(answers)
        await first.check()?.value
        first.notNow()
        let second = model(answers)
        await second.check()?.value
        XCTAssertFalse(second.showsButton)
    }

    func testActivationChecksOnlyAfterTheInterval() async {
        let scheduler = VirtualScheduler()
        let answers = Answers("pi: current")
        let model = model(answers, scheduler: scheduler)
        await model.check()?.value
        scheduler.advance(by: .seconds(30))
        model.appBecameActive()
        XCTAssertEqual(answers.checks, 1)
        scheduler.advance(by: .seconds(31))
        model.appBecameActive()
        await model.checking?.value
        XCTAssertEqual(answers.checks, 2)
    }

    func testUpdateChecksAgainWhenTheInstallerEnds() async {
        let answers = Answers("claude: outdated (status hook)")
        var finish: (@MainActor () -> Void)?
        let model = model(answers) { finish = $0 }
        await model.check()?.value
        model.update()
        XCTAssertEqual(answers.checks, 1, "nothing is checked while the installer runs")
        answers.set("claude: current")
        finish?()
        await model.checking?.value
        XCTAssertEqual(answers.checks, 2)
        XCTAssertFalse(model.showsButton)
    }
}
