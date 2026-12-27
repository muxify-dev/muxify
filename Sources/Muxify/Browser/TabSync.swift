import Foundation
import MuxifyCore
import Observation

/// How an Environment takes a change of a Window's Tabs.
enum TabWrites {
    /// As edits, which leave another client's changes in place (ADR 0148).
    case edits
    /// Only as the Window's whole Browser: a Host with no Host Server, or with one that does not know edits.
    case wholeList
}

/// What came of a batch of edits.
enum TabEditAnswer {
    case edited(EditedTabs)
    /// The server changed nothing, for this reason.
    case refused(String)
    case wholeList
    /// The link ended before an answer. The edits can go again through the next link.
    case undelivered
}

/// The Tabs of one Environment's Windows in one App Window: it shows them as the server had them last with the user's own
/// edits on top, and sends those edits, one batch at a time and in order. It outlives the link, so an edit that the user
/// made while the Environment did not answer goes through the next link.
@MainActor @Observable
final class TabSync {
    @ObservationIgnored private(set) var replica = TabReplica()
    /// How many edits have had no answer for a second.
    private(set) var waiting = 0

    /// The shown Tabs may have changed.
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called before the refused edits leave the shown Tabs.
    @ObservationIgnored var onRefused: ((TabReplica.Batch, String) -> Void)?
    /// The Environment takes no edits, so these Windows need a whole write.
    @ObservationIgnored var onWholeList: ((Set<String>) -> Void)?

    @ObservationIgnored private var link: EnvironmentLink?
    @ObservationIgnored private var serverID: String?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var pause: Scheduled?
    @ObservationIgnored private var slow: Scheduled?
    @ObservationIgnored private var settling: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private let scheduler: any Scheduler

    init(scheduler: any Scheduler) { self.scheduler = scheduler }

    /// Nil for a Window that no read listed and no edit named.
    func tabs(in window: String) -> [WindowTab]? { replica.shown[window]?.tabs }

    /// Takes a read of the server through `link`, and sends the edits through that link from now on. Another server's
    /// Windows are not the ones that the edits name, so the edits go.
    func read(_ snapshot: TmuxSnapshot, through link: EnvironmentLink) {
        if !snapshot.serverRunning || (serverID != nil && snapshot.serverID != nil && serverID != snapshot.serverID) {
            stop()
            replica = TabReplica()
        }
        serverID = snapshot.serverID ?? serverID
        if self.link !== link {
            stop()
            self.link = link
        }
        // `send` drops the edits of a link that takes none.
        if link.tabWrites != .wholeList {
            replica.read(Dictionary(snapshot.windows.map { ($0.id, $0.storedBrowser.tabs) }, uniquingKeysWith: { first, _ in first }))
        }
        changed()
        send()
    }

    func keep(only windows: Set<String>) { replica.keep(only: windows) }

    /// Holds the edits until a read through the next link.
    func stop() {
        sending?.cancel()
        sending = nil
        pause?.cancel()
        pause = nil
        link = nil
    }

    /// A page waits 300 ms for the next one, so a chain of redirects is one edit. Any other edit goes now, after those
    /// before it.
    func add(_ edit: TabEdit, to window: WindowID) {
        replica.add(edit, to: window)
        changed()
        if edit.pageTab == nil {
            send()
        } else if pause == nil {
            pause = scheduler.after(.milliseconds(300)) { [weak self] in self?.send() }
        }
    }

    /// Returns when the server has every edit, or after 5 s, for a request that must see them.
    func settle() async {
        send()
        guard !replica.pending.isEmpty else { return }
        let id = UUID()
        let limit = scheduler.after(.seconds(5)) { [weak self] in self?.settling.removeValue(forKey: id)?.resume() }
        await withCheckedContinuation { settling[id] = $0 }
        limit.cancel()
    }

    func send() {
        pause?.cancel()
        pause = nil
        guard sending == nil, let link, let batch = replica.next() else { return }
        sending = Task { [weak self] in
            let answer = await link.editTabs(batch)
            guard !Task.isCancelled, let self else { return }
            sending = nil
            take(answer, to: batch)
        }
    }

    private func take(_ answer: TabEditAnswer, to batch: TabReplica.Batch) {
        switch answer {
        case .edited(let edited):
            replica.answer(batch.id, with: edited)
        case .refused(let reason):
            Diagnostics.report("Browser Tabs of \(batch.window): refused: \(reason)")
            onRefused?(batch, reason)
            replica.refuse(batch.id)
        case .wholeList:
            let windows = Set(replica.pending.map(\.window.rawValue))
            replica = TabReplica()
            changed()
            onWholeList?(windows)
            return
        case .undelivered:
            pause = scheduler.after(.seconds(1)) { [weak self] in self?.send() }
            return
        }
        changed()
        if pause == nil { send() }
    }

    private func changed() {
        if replica.pending.isEmpty {
            slow?.cancel()
            slow = nil
            if waiting != 0 { waiting = 0 }
            settling.values.forEach { $0.resume() }
            settling.removeAll()
        } else if slow == nil {
            slow = scheduler.after(.seconds(1)) { [weak self] in self?.countWaiting() }
        } else if waiting != 0 {
            countWaiting()
        }
        onChange?()
    }

    private func countWaiting() {
        let count = replica.pending.reduce(0) { $0 + $1.edits.count }
        if waiting != count { waiting = count }
    }
}
