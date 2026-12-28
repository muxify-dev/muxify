import Foundation

/// The form of the Board that the Host Server serves a client, from what the client declared (ADR 0086, ADR 0106). Each
/// older form is a mapping of the newest, in one place (`LegacyBoardWire.swift` for what it sends, `command` for what it
/// asks), and protocol 3 deletes them (ADR 0106, "The removal of the mapping").
enum BoardForm: Hashable, CaseIterable {
    /// No `board`: no Dormant Board Sessions, no `board_sessions` event, the `in_play` form with Open Place cards.
    case withoutBoard
    /// `board` and no `bench-line`: the `in_play` form with no Guests and no Open Place, and no `bench_line` event.
    case inPlay
    /// `bench-line`, which implies `board`.
    case benchLine
    /// `sort-keys` as well, which implies `bench-line` (ADR 0139): the newest form, with the key of each card and of the line.
    case sortKeys

    init(declared: (HostCapability) -> Bool) {
        self = declared(.benchLine) ? (declared(.sortKeys) ? .sortKeys : .benchLine) : declared(.board) ? .inPlay : .withoutBoard
    }

    /// Whether the client knows the Bench line, so the Board goes out as it is.
    private var isNewest: Bool { self == .benchLine || self == .sortKeys }

    /// Whether the client reads the sort keys in the `environment` events as well (ADR 0140).
    var carriesKeys: Bool { self == .sortKeys }

    /// The snapshot as a client of this form reads it: the newest form, or the old one (`LegacySnapshot`).
    func snapshot(_ snapshot: EnvironmentSnapshot) -> WireView {
        switch self {
        case .withoutBoard: WireView(LegacySnapshot(snapshot, withoutBoard: true))
        case .inPlay: WireView(LegacySnapshot(snapshot))
        case .benchLine, .sortKeys: WireView(snapshot)
        }
    }

    func shown(_ shown: EnvironmentShown) -> WireView {
        switch self {
        case .withoutBoard: WireView(LegacyShown(shown, withoutBoard: true))
        case .inPlay: WireView(LegacyShown(shown, withoutBoard: false))
        case .benchLine, .sortKeys: WireView(shown)
        }
    }

    /// `command` as the Host runs it for a client of this form. A client without `bench-line` still sends its old requests
    /// (ADR 0106, protocol 3 removes them): `make_guest` is Unbench, `choose_in_play` is Choose Unbenched with the cards in
    /// the order that the client sends, and `fill_open_place` is refused, since the Board has no Open Place.
    func command(_ command: EnvironmentCommand) throws -> EnvironmentCommand {
        guard !isNewest else { return command }
        switch command {
        case .makeGuest: return .unbenchTopic()
        case .chooseInPlay(let cards): return .chooseUnbenched(cards)
        case .fillOpenPlace(let place):
            throw TopicFailure(kind: .placeNotOpen, phase: .nothingChanged,
                               message: "In Play place \(place) is not an Open Place: the Board has no Open Places.")
        default: return command
        }
    }

    /// `changes` as a client of this form reads them. `state` has applied them; `lockOrders` are its `lockOrders` before.
    func events(_ changes: [EnvironmentChange], state: EnvironmentState, lockOrdersBefore lockOrders: [String: Double]) -> [EnvironmentChange] {
        switch self {
        case .withoutBoard: state.olderClientChanges(changes, lockOrdersBefore: lockOrders)
        case .inPlay: state.boardClientChanges(changes)
        case .benchLine, .sortKeys: changes
        }
    }

    /// A refusal as a client of this form names it: only the clients that know the Bench line get the kinds named for it.
    func failure(_ failure: TopicFailure) -> TopicFailure {
        guard !isNewest else { return failure }
        var older = failure
        switch failure.kind {
        case .cardNotAboveLine: older.kind = .cardNotInPlay
        case .cardNotBelowLine: older.kind = .cardNotBenched
        default: break
        }
        return older
    }
}

/// A snapshot in the form of one client, ready to encode: the newest form, or an old one that only encodes.
struct WireView: Encodable {
    private let write: (Encoder) throws -> Void

    init<Form: Encodable>(_ form: Form) { write = form.encode }

    init(_ write: @escaping (Encoder) throws -> Void) { self.write = write }

    func encode(to encoder: Encoder) throws { try write(encoder) }
}

/// The answer to `environment_show` and to a command that returns the snapshot.
struct SnapshotAnswer: Encodable {
    let snapshot: WireView
}
