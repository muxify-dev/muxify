import Foundation
import MuxifyCore

/// The EnvironmentLinks of one App Window, which the app makes and retires for it (ADR 0089). The window's store asks
/// for the link of an Environment, and hands back each link it stops using. Each App Window has links of its own,
/// because a Host link carries the window's own Client marker and attach.
@MainActor
final class AppWindowLinks {
    private let make: (RemoteEnvironment?) -> EnvironmentLink
    private let cleanup = ConnectionCleanup()

    /// Links that `make` makes. A store test passes one that answers a fake.
    init(make: @escaping (RemoteEnvironment?) -> EnvironmentLink) {
        self.make = make
    }

    /// The app's links. A Host's link keeps its time on `scheduler`, the store's.
    static func app(scheduler: any Scheduler = SystemScheduler.shared) -> AppWindowLinks {
        AppWindowLinks { EnvironmentLinks.make($0, scheduler: scheduler) }
    }

    /// A new link to `environment`, or to this Mac with nil. A link never changes target.
    func link(for environment: RemoteEnvironment?) -> EnvironmentLink {
        make(environment)
    }

    /// The link that shows only Sessions on the master and attach of `link`, once its Host Server cannot run. It
    /// takes them over without `retire`. Nil when `link` has no such link.
    func sessionsOnlyLink(replacing link: EnvironmentLink) -> EnvironmentLink? {
        link.sessionsOnlyLink()
    }

    /// Retires `link` off the main thread and flushes `commands` and `edits`, closes the terminal surface that attached through it
    /// on the main thread, then removes what its transport left on this Mac, and calls `completion`.
    func retire(_ link: EnvironmentLink, flushing commands: [ViewCommand], edits: [TabReplica.Batch] = [],
                closingSurface closeSurface: @escaping () -> Void,
                completion: @escaping () -> Void = {}) {
        cleanup.run(retire: { link.retire(flushing: commands, edits: edits) }, closeSurface: closeSurface,
                    cleanup: { link.cleanup() }, completion: completion)
    }

    /// Calls `completion` once every link handed to `retire` is retired and cleaned up.
    func whenRetired(_ completion: @escaping () -> Void) {
        cleanup.whenFinished(completion)
    }
}
