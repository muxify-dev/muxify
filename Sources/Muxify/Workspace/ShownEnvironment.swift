import Foundation
import MuxifyCore
import Observation

/// A shown Environment other than the App Window's own, whose cards the one Board lists (ADR 0141). It holds that
/// Environment's link, which no terminal attaches through, and keeps what the link's `environment` events last said.
@MainActor @Observable
final class ShownEnvironment {
    /// Nil for Local.
    let environment: RemoteEnvironment?
    @ObservationIgnored let link: EnvironmentLink
    private(set) var contents = TopicContents(records: [])
    private(set) var windows: [TmuxWindow] = []
    private(set) var agents: [Agent] = []
    @ObservationIgnored private var subscription: EnvironmentSubscription?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var readsAgain = false

    init(environment: RemoteEnvironment?, link: EnvironmentLink) {
        self.environment = environment
        self.link = link
    }

    var name: String { environment?.name ?? CardEnvironment.localName }

    func start() {
        try? link.connect()
        subscription = link.subscribe { [weak self] event in self?.receive(event) }
        read()
    }

    func stop() {
        subscription?.cancel()
        subscription = nil
    }

    private func receive(_ event: EnvironmentEvent) {
        switch event {
        case .topics(let contents):
            if self.contents != contents { self.contents = contents }
        case .snapshot(let snapshot):
            apply(snapshot)
        case .changed, .featuresChanged:
            read()
        case .unreachable, .serverStopped, .serverUnavailable, .config, .focusChanged, .windowTaken:
            break
        }
    }

    /// Reads the Environment's Sessions again, one read at a time.
    private func read() {
        guard !isReading else { readsAgain = true; return }
        isReading = true
        let link = self.link
        Task { [weak self] in
            let snapshot = try? await link.snapshot(updating: nil)
            guard let self, self.subscription != nil else { return }
            self.isReading = false
            if let snapshot { self.apply(snapshot) }
            if self.readsAgain {
                self.readsAgain = false
                self.read()
            }
        }
    }

    private func apply(_ snapshot: TmuxSnapshot) {
        if windows != snapshot.windows { windows = snapshot.windows }
        let agents = Agent.list(panes: snapshot.panes, windows: snapshot.windows, ordered: false)
        if self.agents != agents { self.agents = agents }
    }
}
