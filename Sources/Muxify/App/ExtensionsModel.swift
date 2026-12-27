import AppKit
import Observation

/// Whether an Agent on this Mac has no Extension, or one that differs from the copy bundled in the app, and what the
/// Extensions Button shows about it (docs/adr/0130-an-outdated-extension-shows-in-the-header.md). One app-wide instance, so
/// every App Window shows the same.
@MainActor @Observable
final class ExtensionsModel {
    static let shared = ExtensionsModel(defaults: .standard)

    /// The last check's answer. Nil before one, and when the installer did not answer.
    private(set) var report: ExtensionCheckReport?
    private(set) var isChecking = false
    /// The lines that "Not now" hid. The button shows again when a later check finds other lines.
    private(set) var dismissedLines: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private let interval: TimeInterval
    @ObservationIgnored private let runCheck: @Sendable () -> ExtensionCheckReport?
    @ObservationIgnored private let runUpdate: @MainActor (@escaping @MainActor () -> Void) -> Void
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored private var activation: NSObjectProtocol?
    @ObservationIgnored private var recheckWhenDone = false
    @ObservationIgnored private(set) var checking: Task<Void, Never>?
    static let dismissedKey = "extensionsDismissedLines"

    init(defaults: UserDefaults, interval: TimeInterval = 60, scheduler: any Scheduler = SystemScheduler.shared,
         runCheck: @escaping @Sendable () -> ExtensionCheckReport? = { ExtensionInstaller.check() },
         runUpdate: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { ExtensionInstaller.run(completion: $0) }) {
        self.defaults = defaults
        self.interval = interval
        self.scheduler = scheduler
        self.runCheck = runCheck
        self.runUpdate = runUpdate
        dismissedLines = defaults.string(forKey: Self.dismissedKey)
    }

    /// The Agents that the Extensions Popover lists.
    var needingInstall: [ExtensionCheckReport.AgentLine] { report?.needingInstall ?? [] }

    /// The Extensions Button's text. With an outdated and a missing Extension, the outdated one names it.
    var title: String { onlyMissing ? "Extensions not installed" : "Extensions outdated" }
    var actionTitle: String { onlyMissing ? "Install Extensions" : "Update Extensions" }
    private var onlyMissing: Bool { report?.onlyMissing ?? false }

    /// Whether the Extensions Button shows: an Extension is outdated or missing, and "Not now" did not hide these lines.
    var showsButton: Bool {
        guard let report, !report.needingInstall.isEmpty else { return false }
        return report.needingInstallLines != dismissedLines
    }

    /// Checks now and each time the app becomes active, at most once an `interval`. Called once the first App Window
    /// is open.
    func start() {
        guard activation == nil else { return }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        }
        check()
    }

    func appBecameActive() {
        guard scheduler.now.timeIntervalSince(lastCheck) >= interval else { return }
        check()
    }

    /// Runs the check off the main thread. A check asked for while one runs makes the running one's answer stale, so
    /// it runs once more when that one ends.
    @discardableResult
    func check() -> Task<Void, Never>? {
        guard !isChecking else {
            recheckWhenDone = true
            return checking
        }
        isChecking = true
        lastCheck = scheduler.now
        let run = runCheck
        let task = Task {
            let report = await Task.detached { run() }.value
            finish(report)
        }
        checking = task
        return task
    }

    private func finish(_ report: ExtensionCheckReport?) {
        isChecking = false
        if let report {
            self.report = report
            if report.needingInstall.isEmpty { forgetDismissal() }
        }
        guard recheckWhenDone else { return }
        recheckWhenDone = false
        check()
    }

    /// Hides the button until a check finds other lines.
    func notNow() {
        guard let lines = report?.needingInstallLines, !lines.isEmpty else { return }
        dismissedLines = lines
        defaults.set(lines, forKey: Self.dismissedKey)
    }

    /// Runs the installer of Muxify ▸ Install Extensions, then checks again.
    func update() {
        runUpdate { [weak self] in self?.check() }
    }

    private func forgetDismissal() {
        dismissedLines = nil
        defaults.removeObject(forKey: Self.dismissedKey)
    }
}
