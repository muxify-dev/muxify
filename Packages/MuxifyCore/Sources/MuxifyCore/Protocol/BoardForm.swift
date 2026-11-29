import Foundation

/// The form of the Board that the Host Server serves a client, from what the client declared (ADR 0086, ADR 0106). Each
/// older form is a mapping of the newest, in one place, and protocol 3 deletes them (ADR 0106, "The removal of the mapping").
enum BoardForm: Hashable, CaseIterable {
    /// No `board`: no Dormant Board Sessions, no `board_sessions` event, the `in_play` form with Open Place cards.
    case withoutBoard
    /// `board` and no `bench-line`: the `in_play` form with no Guests and no Open Place, and no `bench_line` event.
    case inPlay
    /// `bench-line`, which implies `board`.
    case benchLine

    init(declared: (HostCapability) -> Bool) {
        self = declared(.benchLine) ? .benchLine : declared(.board) ? .inPlay : .withoutBoard
    }

    func snapshot(_ snapshot: EnvironmentSnapshot) -> EnvironmentSnapshot {
        switch self {
        case .withoutBoard: snapshot.withoutBoard
        case .inPlay: snapshot.inPlayForm
        case .benchLine: snapshot
        }
    }

    func shown(_ shown: EnvironmentShown) -> EnvironmentShown {
        var shown = shown
        shown.snapshot = snapshot(shown.snapshot)
        return shown
    }

    /// `changes` as a client of this form reads them. `state` has applied them; `lockOrders` are its `lockOrders` before.
    func events(_ changes: [EnvironmentChange], state: EnvironmentState, lockOrdersBefore lockOrders: [String: Double]) -> [EnvironmentChange] {
        switch self {
        case .withoutBoard: state.olderClientChanges(changes, lockOrdersBefore: lockOrders)
        case .inPlay: state.boardClientChanges(changes)
        case .benchLine: changes
        }
    }

    /// A refusal as a client of this form names it: only the clients that know the Bench line get the kinds named for it.
    func failure(_ failure: TopicFailure) -> TopicFailure {
        guard self != .benchLine else { return failure }
        var older = failure
        switch failure.kind {
        case .cardNotAboveLine: older.kind = .cardNotInPlay
        case .cardNotBelowLine: older.kind = .cardNotBenched
        default: break
        }
        return older
    }
}
