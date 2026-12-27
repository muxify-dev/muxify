import Foundation
import MuxifyCore

/// Finds a Client that stopped to answer. It runs only while a request waits, and each byte from the Client starts its
/// time again, so a slow link that still carries data stays.
///
/// The limits come from a tmux server with 48 Panes. Idle, it answers in under 2 ms, and a new Client needs 12 ms. With
/// ten times more running processes than CPU cores, tmux was silent for up to 4 s, and a new Client needed up to 14 s.
/// A Host can be slower than that: it then gets the notice, and at worst a new Client that it did not need.
@MainActor
final class AnswerWatch {
    /// Twice the longest silence of a busy server.
    static let asksAfter = LinkWatch.askAfter
    /// The question had the same time as the request before it.
    static let saysSoAfter = LinkWatch.reportAfter
    /// Four times what a new Client needs on a busy server, as that is the price of a wrong guess. It doubles with each
    /// Client in a row that failed, up to 4 minutes: a Host that is only slow gets fewer Clients, not more.
    static func replacesAfter(failures: Int) -> Duration { LinkWatch.replaceAfter(failures: failures) }

    enum Finding: Equatable {
        /// Ask tmux something that changes nothing.
        case ask
        case silent
        case dead
        /// The Client sent something again. `wasSilent`: after `silent`.
        case answered(wasSilent: Bool)
    }

    private enum State {
        /// No request waits.
        case idle
        case waiting(next: Scheduled), asked(next: Scheduled), silent(next: Scheduled)
    }

    private var state = State.idle
    private var failures = 0
    /// The last byte, or the first request after an idle time.
    private var quietSince = Date.distantPast
    private let scheduler: any Scheduler
    private let found: (Finding) -> Void

    init(scheduler: any Scheduler, found: @escaping (Finding) -> Void) {
        self.scheduler = scheduler
        self.found = found
    }

    /// The time since the Client last sent something, while a request waits.
    var quiet: TimeInterval { scheduler.now.timeIntervalSince(quietSince) }

    /// A request waits now. `failures`: the Clients in a row that did not attach.
    func requestWaits(failures: Int) {
        guard case .idle = state else { return }
        self.failures = failures
        quietSince = scheduler.now
        wait(Self.asksAfter)
    }

    func heard() {
        switch state {
        case .idle: return
        // The timer looks at `quietSince` when it runs, so a flood of output sets no timers.
        case .waiting: quietSince = scheduler.now
        case .asked(let next), .silent(let next):
            next.cancel()
            var wasSilent = false
            if case .silent = state { wasSilent = true }
            found(.answered(wasSilent: wasSilent))
            quietSince = scheduler.now
            wait(Self.asksAfter)
        }
    }

    /// No request waits any more, or the Client is gone.
    func stop() {
        switch state {
        case .idle: break
        case .waiting(let next), .asked(let next), .silent(let next): next.cancel()
        }
        state = .idle
    }

    private func wait(_ time: Duration) {
        state = .waiting(next: scheduler.after(time) { [weak self] in
            guard let self else { return }
            let left = Self.asksAfter.timeInterval - quiet
            guard left <= 0 else { return wait(.seconds(left)) }
            state = .asked(next: scheduler.after(Self.saysSoAfter - Self.asksAfter) { [weak self] in
                guard let self else { return }
                state = .silent(next: scheduler.after(Self.replacesAfter(failures: failures) - Self.saysSoAfter) { [weak self] in
                    self?.state = .idle
                    self?.found(.dead)
                })
                found(.silent)
            })
            found(.ask)
        })
    }
}
