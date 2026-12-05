import AppKit
import ApplicationServices
import MuxifyCore
import Observation

/// What the Permissions window shows, and when it opens itself (ADR 0115). macOS checks a program in a Pane against
/// the Session Helper, so the helper reports its grants, and Muxify's own tell which optional grant the user already
/// gave to Muxify and so most likely wants for the Sessions.
@MainActor @Observable
final class PermissionsModel {
    /// The helper's grants at the last check. Nil before one, outside an app bundle, and when the helper did not answer.
    private(set) var helper: GrantReport?
    /// Muxify's own grants at the last check. Empty before one, so a launch asks macOS nothing: each ask writes to the
    /// TCC database, and in a verify run, where no check runs, those writes took the run's Accessibility grant away.
    private(set) var muxify = GrantReport(states: [:])
    private(set) var isChecking = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var watch: GrantWatch
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored private var activation: NSObjectProtocol?
    /// A new build is blocked from Local Network for a few seconds and then works, and macOS may have its prompt open.
    /// So an automatic check believes a missing Local Network only when it is still missing this long after.
    @ObservationIgnored private let localNetworkRecheck: TimeInterval
    @ObservationIgnored private let interval: TimeInterval
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private let runCheck: @Sendable () -> GrantReport?
    /// Shows the window. The model calls it only while Muxify is the active app.
    @ObservationIgnored var showWindow: () -> Void = {}

    init(defaults: UserDefaults, localNetworkRecheck: TimeInterval = 15, interval: TimeInterval = 60,
         scheduler: any Scheduler = SystemScheduler.shared,
         runCheck: @escaping @Sendable () -> GrantReport? = { SessionHelper.check() }) {
        self.defaults = defaults
        self.scheduler = scheduler
        self.localNetworkRecheck = localNetworkRecheck
        self.interval = interval
        self.runCheck = runCheck
        watch = GrantWatch(defaults: defaults)
    }

    /// Checks now and each time the app becomes active, at most once a `interval`. Called once the first App Window
    /// is open, so a prompt or the window never comes before the app does.
    func start() {
        guard activation == nil else { return }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        check(confirmingLocalNetwork: true)
    }

    private func checkIfDue() {
        guard scheduler.now.timeIntervalSince(lastCheck) >= interval else { return }
        check(confirmingLocalNetwork: true)
    }

    /// A check the user asked for shows the helper's answer as it is.
    func checkAgain() {
        check(confirmingLocalNetwork: false)
    }

    private func check(confirmingLocalNetwork: Bool) {
        guard !isChecking else { return }
        isChecking = true
        lastCheck = scheduler.now
        let run = runCheck, recheck = localNetworkRecheck
        Task {
            let report = await Task.detached {
                var report = run()
                if confirmingLocalNetwork, report?.states[.localNetwork] == .missing {
                    Thread.sleep(forTimeInterval: recheck)
                    report = run() ?? report
                }
                return report
            }.value
            finish(report)
        }
    }

    private func finish(_ report: GrantReport?) {
        isChecking = false
        helper = report
        muxify = Self.muxifyGrants()
        guard let report else { return }
        var next = watch
        let opens = next.observe(helper: report, muxify: muxify)
        // Not active: leave the memory as it was, so the next check that finds the app active opens the window.
        guard !opens || NSApp.isActive else { return }
        watch = next
        next.save(to: defaults)
        if opens { showWindow() }
    }

    func state(of grant: Grant) -> GrantState? { helper?.states[grant] }
    func muxifyHas(_ grant: Grant) -> Bool { muxify.states[grant] == .allowed }
    func needsAttention(_ grant: Grant) -> Bool {
        GrantWatch.needsAttention(grant, helper: state(of: grant), muxifyHas: muxifyHas(grant))
    }

    /// Muxify's own Accessibility and Full Disk Access. Local Network has no call to ask it, and Muxify's own does not
    /// matter for it.
    nonisolated static func muxifyGrants() -> GrantReport {
        let home = NSHomeDirectory()
        let descriptor = Darwin.open(home + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        let deniedFullDisk = descriptor < 0 && (errno == EPERM || errno == EACCES)
        if descriptor >= 0 { close(descriptor) }
        return GrantReport(states: [
            .accessibility: AXIsProcessTrusted() ? .allowed : .missing,
            .fullDiskAccess: deniedFullDisk ? .missing : .allowed,
        ])
    }
}
