import Foundation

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

/// The line of cells that tmux keeps between two Panes: one column wide for a split to the right, one row high for a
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
    /// Nil where no `resize-pane` moves the border.
    public let handle: Handle?

    public init(split: Side, cells: CellRect, handle: Handle?) {
        self.split = split
        self.cells = cells
        self.handle = handle
    }
}

/// Where tmux puts each Pane of a Window, so that Muxify can draw at a Pane's own place.
///
/// Reads both forms of `#{window_layout}` and `%layout-change`: the text form (`306f,160x40,0,0{80x40,0,0,0,…}`), and
/// the JSON form of tmux 3.8. The text form has no floating Panes. The layout of a Zoomed Window still has every Pane
/// at its place before the Zoom; `#{window_visible_layout}` has only the Zoomed one.
public struct WindowLayout: Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    /// The tiled Panes from left to right and top to bottom, then the floating ones from the bottom up. So the last Pane
    /// at a place is the one that shows there.
    public let panes: [PlacedPane]
    public let borders: [PaneBorder]

    /// Nil for a text that is not a whole layout, so a caller never places a Pane by half of one.
    public init?(_ text: String) {
        guard let root = text.hasPrefix("{") ? Cell(json: text) : Cell(text: text) else { return nil }
        var tiled: [PlacedPane] = [], floating: [(pane: PlacedPane, depth: Int)] = [], borders: [PaneBorder] = []
        root.collect(&tiled, &floating, &borders)
        let panes = tiled + floating.sorted { $0.depth > $1.depth }.map(\.pane)
        guard !panes.isEmpty, Set(panes.map(\.id)).count == panes.count else { return nil }
        columns = root.cells.columns
        rows = root.cells.rows
        self.panes = panes
        self.borders = borders
    }
}

/// One node of tmux's layout tree: a Pane, or a row or column of nodes.
private struct Cell {
    enum Content {
        /// `depth` is only on a floating Pane: 0 for the one on top.
        case pane(PaneID, depth: Int?)
        case split(PaneBorder.Side, [Cell])
    }

    let cells: CellRect
    let content: Content

    var floats: Bool {
        if case .pane(_, depth: .some) = content { true } else { false }
    }

    func collect(_ tiled: inout [PlacedPane], _ floating: inout [(pane: PlacedPane, depth: Int)], _ borders: inout [PaneBorder]) {
        switch content {
        case .pane(let id, let depth?):
            floating.append((PlacedPane(id: id, cells: cells, floats: true), depth))
        case .pane(let id, nil):
            tiled.append(PlacedPane(id: id, cells: cells))
        case .split(let side, let children):
            children.forEach { $0.collect(&tiled, &floating, &borders) }
            // Each border follows a tiled child that is not the last. A floating Pane takes no room in the split.
            let placed = children.filter { !$0.floats }
            for (child, next) in zip(placed, placed.dropFirst()) {
                // tmux moves the border after a child, and for the last child the one before it.
                let handle = child.pane(across: side).map(PaneBorder.Handle.before)
                    ?? (next.isLast(of: children) ? next.pane(across: side).map(PaneBorder.Handle.after) : nil)
                borders.append(PaneBorder(split: side, cells: side == .right
                    ? CellRect(left: child.cells.left + child.cells.columns, top: cells.top, columns: 1, rows: cells.rows)
                    : CellRect(left: cells.left, top: child.cells.top + child.cells.rows, columns: cells.columns, rows: 1),
                    handle: handle))
            }
        }
    }

    /// A Pane that is as wide, or as high, as this node. `resize-pane` changes the nearest split of its direction above
    /// the Pane, so a Pane in a nested split of the same direction moves a border of that one.
    private func pane(across side: PaneBorder.Side) -> PaneID? {
        switch content {
        case .pane(let id, depth: nil): id
        case .pane: nil
        case .split(side, _): nil
        case .split(_, let children): children.lazy.compactMap { $0.pane(across: side) }.first
        }
    }

    private func isLast(of children: [Cell]) -> Bool { children.last?.cells == cells }
}

// MARK: - The JSON form

private extension Cell {
    /// tmux's own keys. `z`, the place in the stack, is only on a floating Pane.
    struct Node: Decodable {
        let t: String
        let x, y, w, h: Int
        let I: String?
        let z: Int?
        let c: [Node]?
    }

    struct Document: Decodable { let L: Node }

    init?(json: String) {
        guard let document = try? JSONDecoder().decode(Document.self, from: Data(json.utf8)) else { return nil }
        self.init(document.L)
    }

    init?(_ node: Node) {
        cells = CellRect(left: node.x, top: node.y, columns: node.w, rows: node.h)
        switch node.t {
        case "p":
            guard let id = node.I.flatMap(PaneID.init(rawValue:)) else { return nil }
            content = .pane(id, depth: node.z)
        case "h", "v":
            let nodes = node.c ?? []
            let children = nodes.compactMap(Cell.init)
            guard !children.isEmpty, children.count == nodes.count else { return nil }
            content = .split(node.t == "h" ? .right : .down, children)
        default:
            return nil
        }
    }
}

// MARK: - The text form

private extension Cell {
    /// `<checksum>,` and then one node.
    init?(text: String) {
        guard let comma = text.firstIndex(of: ",") else { return nil }
        var rest = text[text.index(after: comma)...]
        self.init(reading: &rest)
        guard rest.isEmpty else { return nil }
    }

    /// Takes one node off the front: `<columns>x<rows>,<left>,<top>`, then `,<Pane number>`, `{…}` for a split to the
    /// right, or `[…]` for a split down.
    init?(reading rest: inout Substring) {
        guard let columns = rest.takeNumber(), rest.take("x"), let rows = rest.takeNumber(), rest.take(","),
              let left = rest.takeNumber(), rest.take(","), let top = rest.takeNumber() else { return nil }
        cells = CellRect(left: left, top: top, columns: columns, rows: rows)
        if rest.take(",") {
            guard let number = rest.takeNumber(), let id = PaneID(rawValue: "%\(number)") else { return nil }
            content = .pane(id, depth: nil)
            return
        }
        let side: PaneBorder.Side
        if rest.take("{") { side = .right } else if rest.take("[") { side = .down } else { return nil }
        var children: [Cell] = []
        repeat {
            guard let child = Cell(reading: &rest) else { return nil }
            children.append(child)
        } while rest.take(",")
        guard rest.take(side == .right ? "}" : "]") else { return nil }
        content = .split(side, children)
    }
}

private extension Substring {
    mutating func take(_ character: Character) -> Bool {
        guard first == character else { return false }
        removeFirst()
        return true
    }

    mutating func takeNumber() -> Int? {
        let digits = prefix { $0.isASCII && $0.isNumber }
        removeFirst(digits.count)
        return Int(digits)
    }
}
