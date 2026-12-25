import Foundation
import MuxifyCore

/// Where the Terminal draws its cells, in points from the Terminal's top left.
struct TerminalGrid: Equatable {
    let columns: Int
    let rows: Int
    let cell: CGSize
    /// The top left of the first cell. Ghostty's window padding lies before it.
    let origin: CGPoint

    init(columns: Int, rows: Int, cell: CGSize, origin: CGPoint) {
        self.columns = columns
        self.rows = rows
        self.cell = cell
        self.origin = origin
    }

    /// Reads the origin from what Ghostty says about two places, since its C API gives no window padding. In pixels:
    /// the text of the first cell starts at `padding.left` and has its baseline at `padding.top + cell.height - baseline`,
    /// and the IME point is under the cursor's row, at `padding.top + (row + 1) * cell.height`. Their difference is
    /// `row * cell.height + baseline`, which gives the baseline whatever row the cursor is in. Nil when the grid that
    /// follows does not lie on the screen.
    init?(columns: Int, rows: Int, cellPixels: (width: Int, height: Int), screenPixels: (width: Int, height: Int),
          firstText: CGPoint, imeBottom: CGFloat, scale: CGFloat) {
        guard columns > 0, rows > 0, cellPixels.width > 0, cellPixels.height > 0, scale > 0 else { return nil }
        let textX = Int((firstText.x * scale).rounded()), textY = Int((firstText.y * scale).rounded())
        let drop = Int((imeBottom * scale).rounded()) - textY
        guard drop >= 0 else { return nil }
        let top = textY - cellPixels.height + drop % cellPixels.height
        guard textX >= 0, top >= 0, textX + columns * cellPixels.width <= screenPixels.width,
              top + rows * cellPixels.height <= screenPixels.height else { return nil }
        self.init(columns: columns, rows: rows,
                  cell: CGSize(width: CGFloat(cellPixels.width) / scale, height: CGFloat(cellPixels.height) / scale),
                  origin: CGPoint(x: CGFloat(textX) / scale, y: CGFloat(top) / scale))
    }
}

/// Where each Pane of a Window shows on the Terminal, so that Muxify can draw at a Pane's own place.
struct PaneFrames: Equatable {
    private struct Placed: Equatable {
        let pane: PaneID
        let frame: CGRect
    }

    /// In the order of `WindowLayout.panes`.
    private let placed: [Placed]

    /// Nil when the geometry cannot be trusted: the Window is not the size that the Terminal's grid leaves beside tmux's
    /// status line, as while another Client of another size holds the Window's size. A Zoomed Pane has the whole Window.
    init?(_ layout: WindowLayout, zoomed: PaneID?, statusRows: StatusRows, grid: TerminalGrid) {
        guard layout.columns == grid.columns, layout.rows == grid.rows - statusRows.above - statusRows.below else { return nil }
        let frame = { (cells: CellRect) in
            CGRect(x: grid.origin.x + CGFloat(cells.left) * grid.cell.width,
                   y: grid.origin.y + CGFloat(statusRows.above + cells.top) * grid.cell.height,
                   width: CGFloat(cells.columns) * grid.cell.width, height: CGFloat(cells.rows) * grid.cell.height)
        }
        if let zoomed {
            placed = [Placed(pane: zoomed, frame: frame(CellRect(left: 0, top: 0, columns: layout.columns, rows: layout.rows)))]
        } else {
            placed = layout.panes.map { Placed(pane: $0.id, frame: frame($0.cells)) }
        }
    }

    subscript(pane pane: PaneID) -> CGRect? { placed.first { $0.pane == pane }?.frame }

    /// The Pane that shows at `point`; a floating Pane lies on top of the others. Nil on a border, on the status line and
    /// in the padding.
    func pane(at point: CGPoint) -> PaneID? {
        placed.last { $0.frame.contains(point) }?.pane
    }
}
