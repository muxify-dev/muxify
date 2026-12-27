public enum PaneState: Equatable, Sendable {
    case loading, lastPicture(Reason), live
    public enum Reason: Sendable { case linkDown, lateRead, newSize }
}

public struct PanePicture: Sendable {
    public enum Change: Equatable, Sendable {
        case unchanged, keep(for: Duration), load
    }

    public private(set) var state = PaneState.loading
    public private(set) var generation = 0
    private var size: (columns: Int, rows: Int)?
    private let limit: Duration

    public init(limit: Duration) {
        self.limit = limit
    }

    /// A drag can change the grid several times before one draw. Keep the first picture and its original deadline.
    public mutating func resize(columns: Int, rows: Int, canKeepPicture: Bool) -> Change {
        let previous = size
        size = (columns, rows)
        guard let previous, previous != (columns, rows) else { return .unchanged }
        generation += 1
        guard state == .live else { return .unchanged }
        guard canKeepPicture else {
            state = .loading
            return .load
        }
        state = .lastPicture(.newSize)
        return .keep(for: limit)
    }

    public mutating func expired() -> Bool {
        guard state == .lastPicture(.newSize) else { return false }
        state = .loading
        return true
    }

    /// Pass the generation that the Surface had when it got the screen.
    public mutating func didDraw(generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        state = .live
        return true
    }
}

/// The first size opens the Window. Each later change gives a screen one interval to draw before the next change.
public struct WindowSizing: Sendable {
    public enum Action: Equatable, Sendable {
        case none, open, resize(checkAfter: Duration)
    }

    private var size: (columns: Int, rows: Int)?
    private var waiting = false
    private let interval: Duration

    public init(interval: Duration) {
        self.interval = interval
    }

    public mutating func fit(columns: Int, rows: Int) -> Action {
        guard !waiting else { return .none }
        let previous = size
        size = (columns, rows)
        guard let previous else { return .open }
        guard previous != (columns, rows) else { return .none }
        waiting = true
        return .resize(checkAfter: interval)
    }

    public mutating func elapsed() {
        waiting = false
    }
}
