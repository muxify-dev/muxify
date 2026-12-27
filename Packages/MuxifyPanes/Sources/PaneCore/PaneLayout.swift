/// A rectangle of a Window, in cells from its top left.
public struct CellRect: Hashable, Sendable {
    public let left: Int
    public let top: Int
    public let columns: Int
    public let rows: Int

    public init(left: Int, top: Int, columns: Int, rows: Int) {
        self.left = left
        self.top = top
        self.columns = columns
        self.rows = rows
    }
}

/// A Pane at its place in the Window. A floating Pane lies on top of the others.
public struct PlacedPane: Hashable, Sendable {
    public let id: PaneID
    public let cells: CellRect
    public let floats: Bool

    public init(id: PaneID, cells: CellRect, floats: Bool = false) {
        self.id = id
        self.cells = cells
        self.floats = floats
    }
}

/// The line of cells between two Panes: one column wide for a split to the right, one row high for a
/// split down.
public struct PaneBorder: Hashable, Sendable {
    public enum Side: Hashable, Sendable { case right, down }
    /// A Pane whose own size moves the border.
    public enum Handle: Hashable, Sendable {
        /// It ends at the border, or it starts there.
        case before(PaneID), after(PaneID)
    }

    public let split: Side
    public let cells: CellRect
    /// Nil where no Pane can move the border.
    public let handle: Handle?

    public init(split: Side, cells: CellRect, handle: Handle?) {
        self.split = split
        self.cells = cells
        self.handle = handle
    }
}

public struct WindowLayout: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    /// The tiled Panes from left to right and top to bottom, then the floating ones from the bottom up. So the last Pane
    /// at a place is the one that shows there.
    public let panes: [PlacedPane]
    public let borders: [PaneBorder]

    public init(columns: Int, rows: Int, panes: [PlacedPane], borders: [PaneBorder]) {
        self.columns = columns
        self.rows = rows
        self.panes = panes
        self.borders = borders
    }
}
