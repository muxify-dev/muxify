import Foundation
import PaneCore

/// One Client's current layout and screen reads. The caller delivers replies and output in wire order.
public struct TmuxPaneMachine: PaneMachine {
    public enum Event: Sendable {
        case layout(WindowLayout, zoomed: Bool, active: PaneID?)
        case paused(PaneID)
        case output(PaneID, Data)
        case reply(ScreenRead, [ScreenRead.Reply])
        case wake(Wake)
        case disconnected, reset
    }

    public enum Action: Sendable {
        case layout(WindowLayout, zoomed: PaneID?, active: PaneID, added: Bool)
        case capture(ScreenRead)
        case screen(PaneID, Data)
        case output(PaneID, Data)
        case screenLate(PaneID, reason: String?)
        case failed(PaneID, attempt: Int, reason: String, delay: TimeInterval)
        case wake(Wake, after: Duration)
        case cancel(Wake)
    }

    public enum Wake: Hashable, Sendable {
        case grace(ScreenRead)
        case retry(ScreenRead)
    }

    public private(set) var shown: (layout: WindowLayout, zoomed: PaneID?, active: PaneID)?
    private var panes: [PaneID: ScreenState] = [:]
    private var titles: [PaneID: ProgramTitle] = [:]
    private var serial = 0

    private enum ScreenState {
        case shown
        case reading(Wait, again: Bool)
        case failed(Wait)
    }

    /// The first failure keeps the original grace period. A retry never hides an existing notice.
    private struct Wait {
        let read: ScreenRead
        var failures = 0
        var reason: String?
        var isLate = false
    }

    public init() {}

    public func isShown(_ pane: PaneID) -> Bool {
        if case .shown = panes[pane] { return true }
        return false
    }

    public static func clientSize(columns: Int, rows: Int) -> String {
        "refresh-client -C \(max(1, columns))x\(max(1, rows))"
    }

    public static func resizePane(_ pane: PaneID, columns: Int?, rows: Int?) -> String {
        let size = (columns.map { " -x \($0)" } ?? "") + (rows.map { " -y \($0)" } ?? "")
        return "resize-pane -t \(pane.rawValue)\(size)"
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch event {
        case .disconnected:
            return keepScreens(of: [])
        case .reset:
            shown = nil
            return keepScreens(of: [])
        case .output(let pane, let data):
            return isShown(pane) ? [.output(pane, titles[pane, default: ProgramTitle()].removed(from: data))] : []
        case .paused(let pane):
            return panes[pane] == nil ? [] : readScreen(of: pane)
        case .layout(let layout, let zoomed, let active):
            return apply(layout, zoomed: zoomed, active: active)
        case .reply(let read, let replies):
            return answered(read, replies)
        case .wake(.retry(let read)):
            guard case .failed(let wait) = panes[read.pane], wait.read == read else { return [] }
            return readScreen(of: read.pane)
        case .wake(.grace(let read)):
            let reason: String?
            switch panes[read.pane] {
            case .reading(var wait, let again) where wait.read == read:
                wait.isLate = true
                reason = wait.reason
                panes[read.pane] = .reading(wait, again: again)
            case .failed(var wait) where wait.read == read:
                wait.isLate = true
                reason = wait.reason
                panes[read.pane] = .failed(wait)
            default: return []
            }
            return [.screenLate(read.pane, reason: reason)]
        }
    }

    private mutating func keepScreens(of kept: Set<PaneID>) -> [Action] {
        var actions: [Action] = []
        for (pane, state) in panes where !kept.contains(pane) {
            switch state {
            case .shown: break
            case .reading(let wait, _): actions.append(.cancel(.grace(wait.read)))
            case .failed(let wait):
                actions.append(.cancel(.grace(wait.read)))
                actions.append(.cancel(.retry(wait.read)))
            }
            panes[pane] = nil
            titles[pane] = nil
        }
        return actions
    }

    private mutating func apply(_ layout: WindowLayout, zoomed: Bool, active: PaneID?) -> [Action] {
        let ids = layout.panes.map(\.id)
        let zoomedPane = zoomed ? ids.first : nil
        guard let pane = zoomedPane ?? active.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first,
              shown.map({ $0 != (layout, zoomedPane, pane) }) ?? true else { return [] }
        let before = Dictionary(uniqueKeysWithValues: (shown?.layout.panes ?? []).map { ($0.id, $0.cells) })
        shown = (layout, zoomedPane, pane)
        var actions = keepScreens(of: Set(ids))
        let added = ids.contains { panes[$0] == nil }
        actions.append(.layout(layout, zoomed: zoomedPane, active: pane, added: added))
        // tmux and the Surface can wrap the old lines differently after a change of size.
        for placed in layout.panes {
            let resized = before[placed.id].map { ($0.columns, $0.rows) != (placed.cells.columns, placed.cells.rows) } ?? false
            if panes[placed.id] == nil || resized { actions += readScreen(of: placed.id) }
        }
        return actions
    }

    private mutating func readScreen(of pane: PaneID) -> [Action] {
        switch panes[pane] {
        case .reading(let wait, _):
            // A drag needs one more capture at the newest size, however many sizes it passed through.
            panes[pane] = .reading(wait, again: true)
            return []
        case .failed(let wait):
            panes[pane] = .reading(wait, again: false)
            return [.cancel(.retry(wait.read)), .capture(wait.read)]
        case .shown, nil:
            serial += 1
            let read = ScreenRead(pane: pane, serial: serial)
            panes[pane] = .reading(Wait(read: read), again: false)
            return [.wake(.grace(read), after: ScreenRead.grace), .capture(read)]
        }
    }

    private mutating func answered(_ read: ScreenRead, _ replies: [ScreenRead.Reply]) -> [Action] {
        let pane = read.pane
        guard case .reading(var wait, let again) = panes[pane], wait.read == read else { return [] }
        guard replies.count == 6, replies.allSatisfy(\.ok), let state = replies[1].lines.first else {
            let reason = replies.first { !$0.ok }?.lines.map { String(decoding: $0, as: UTF8.self) }
                .joined(separator: "\n") ?? "tmux gave no screen"
            let delay = ScreenRead.pause(after: wait.failures)
            wait.failures += 1
            wait.reason = reason
            panes[pane] = .failed(wait)
            var actions: [Action] = [.failed(pane, attempt: wait.failures, reason: reason, delay: delay),
                                     .wake(.retry(read), after: .seconds(delay))]
            if wait.isLate { actions.append(.screenLate(pane, reason: reason)) }
            return actions
        }
        panes[pane] = .shown
        var actions: [Action] = [.cancel(.grace(read))]
        if again { return actions + readScreen(of: pane) }
        let screen = PaneScreen(state: String(decoding: state, as: UTF8.self), history: replies[2].lines,
                                visible: replies[3].lines, saved: replies[4].lines, pending: replies[5].lines)
        // The screen ends with the start of a sequence that the Pane has not finished, so a title can go on after it.
        var title = ProgramTitle()
        actions.append(.screen(pane, title.removed(from: screen.bytes)))
        titles[pane] = title
        return actions
    }
}
