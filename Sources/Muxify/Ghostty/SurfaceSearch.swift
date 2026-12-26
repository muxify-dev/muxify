import Foundation
import MuxifyCore

/// Find in the lines that a native Pane's Surface has. Ghostty marks each match and scrolls to the current one.
@MainActor
final class SurfaceSearch {
    let pane: PaneID
    private weak var surface: TerminalSurfaceView?
    private let isActivePane: () -> Bool
    /// Ghostty counts the matches of a new query first, and has no current one until it is told to go to one.
    private var goesToFirst = false
    /// Empty when no search runs.
    private var query = ""
    /// Searches that were ended and still report. Each one's last report is a total of nil.
    private var ending = 0
    private var total: Int?
    private var selected: Int?
    var onStatus: (FindStatus) -> Void = { _ in }

    init(_ pane: PaneID, on surface: TerminalSurfaceView, isActive: @escaping () -> Bool) {
        self.pane = pane
        self.surface = surface
        isActivePane = isActive
        surface.onSearch = { [weak self] in self?.found($0) }
        surface.onNewScreen = { [weak self] in
            guard let self, !self.query.isEmpty else { return }
            _ = run(.query, query: self.query)
        }
    }

    var isActive: Bool { isActivePane() }

    /// False when the Pane is gone.
    func run(_ step: PaneSearch.Step, query: String) -> Bool {
        guard let surface, surface.surface != nil else { return false }
        switch step {
        case .query:
            // Ghostty reports nothing for a query that differs from the last one only in capitals, so each is a new search.
            if !self.query.isEmpty {
                ending += 1
                surface.performBinding("end_search")
            }
            self.query = query
            goesToFirst = !query.isEmpty
            (total, selected) = (nil, nil)
            onStatus(.idle)
            if !query.isEmpty { surface.performBinding("search:\(query)") }
        case .next: surface.performBinding("navigate_search:next")
        case .previous: surface.performBinding("navigate_search:previous")
        }
        return true
    }

    /// Takes the marks away and shows the newest output again.
    func end() {
        surface?.onSearch = nil
        surface?.onNewScreen = nil
        surface?.performBinding("end_search")
        surface?.performBinding("scroll_to_bottom")
    }

    private func found(_ report: TerminalSurfaceView.SearchReport) {
        guard ending == 0 else {
            if report == .total(nil) { ending -= 1 }
            return
        }
        switch report {
        case .total(let count): total = count
        case .selected(let index): selected = index
        }
        if goesToFirst, let total, total > 0 {
            goesToFirst = false
            surface?.performBinding("navigate_search:next")
        }
        guard let total else { return onStatus(.idle) }
        if total == 0 {
            onStatus(.notFound)
        } else if let selected {
            onStatus(.match(index: selected, total: total))
        }
    }
}
