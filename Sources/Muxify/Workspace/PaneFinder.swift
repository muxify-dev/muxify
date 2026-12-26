import Foundation
import Observation
import MuxifyCore

/// Find in Pane (ADR 0051): searches the history of the current Window's active Pane, from a find bar over the
/// Terminal. tmux copy mode, or the Surface of a native Pane that has all its lines, highlights every match and
/// scrolls the Pane to the current one.
@MainActor @Observable
final class PaneFinder: Finder {
    private(set) var isShown = false
    var findQuery = "" {
        didSet { if findQuery != oldValue { search(.query) } }
    }
    private(set) var findStatus = FindStatus.idle
    var findFieldFocusRequested = false
    /// The find field has Focus. What the user types there is the Terminal's, so Browser keybinds do not act.
    var findFieldHasFocus = false

    /// Runs a view command on the App Window's Environment. False when it cannot run one now.
    @ObservationIgnored var view: (ViewCommand, @escaping (Result<String, Error>) -> Void) -> Bool = { _, _ in false }
    /// Asks for the search in the active native Pane's Surface. Nil without native Panes.
    @ObservationIgnored var surfaceSearch: () -> ((@escaping (SurfaceSearch?) -> Void) -> Void)? = { nil }
    /// What runs the search until the bar closes.
    private enum Place {
        case asking, tmux, surface(SurfaceSearch)
    }
    @ObservationIgnored private var place: Place?
    /// The Window whose active Pane the search starts in.
    @ObservationIgnored var windowID: () -> String? = { nil }
    /// `ui.find_colors` as tmux styles.
    @ObservationIgnored var styles: () -> PaneSearch.Styles = { PaneSearch.Styles(match: "", current: "") }
    /// The Pane that the first step searched. The search stays in it until the bar closes.
    @ObservationIgnored private var pane: String?
    /// Drops the answers of steps that a later step or a close replaced.
    @ObservationIgnored private var generation = 0
    /// tmux's count of the query's matches, which a step that tmux gives no count for keeps.
    @ObservationIgnored private var total: Int?

    /// Shows the bar and selects the text of its field. A shown bar keeps its search.
    func show() {
        findFieldFocusRequested = true
        guard !isShown else { return }
        isShown = true
        if !findQuery.isEmpty { search(.query) }
    }

    func findNext() { step(.next) }
    func findPrevious() { step(.previous) }

    private func step(_ step: PaneSearch.Step) {
        if findQuery.isEmpty { show() } else { search(step) }
    }

    /// Closes the bar when the searched Pane is its Window's active Pane, which a key typed in the Terminal, such
    /// as Esc, went to. With another Pane active, the key was that Pane's, and the bar stays. True takes the key: a
    /// native Pane is in no copy mode, so its program would get it.
    func closeIfPaneIsActive() -> Bool {
        guard isShown else { return false }
        if case .surface(let search) = place {
            guard search.isActive else { return false }
            close()
            return true
        }
        guard let pane else {
            close()
            return false
        }
        let current = generation
        let submitted = view(.paneIsActive(pane: pane)) { [weak self] result in
            guard let self, self.generation == current, self.pane == pane,
                  case .success(let output) = result, output.trimmingCharacters(in: .whitespacesAndNewlines) == "1" else { return }
            self.close()
        }
        if !submitted { close() }
        return false
    }

    /// Hides the bar and leaves copy mode, so the Pane shows its newest output again.
    func close() {
        guard isShown else { return }
        isShown = false
        findFieldHasFocus = false
        findStatus = .idle
        generation += 1
        if case .surface(let search) = place { search.end() }
        place = nil
        if let pane { _ = view(.cancelFind(pane: pane)) { _ in } }
        pane = nil
    }

    private func search(_ step: PaneSearch.Step) {
        guard isShown else { return }
        switch place {
        // A lost link gives no answer, so each step asks again. The answer searches for the query as it is then.
        case nil, .asking: findPlace()
        case .tmux: searchInTmux(step)
        case .surface(let search):
            if !search.run(step, query: findQuery) {
                place = nil
                findStatus = .idle
                self.search(.query)
            }
        }
    }

    private func findPlace() {
        guard let ask = surfaceSearch() else {
            place = .tmux
            return searchInTmux(.query)
        }
        place = .asking
        generation += 1
        let current = generation
        ask { [weak self] found in
            guard let self, self.generation == current else { return }
            found?.onStatus = { [weak self] in self?.findStatus = $0 }
            self.place = found.map(Place.surface) ?? .tmux
            self.search(.query)
        }
    }

    private func searchInTmux(_ step: PaneSearch.Step) {
        guard isShown, let target = pane ?? windowID() else { return }
        generation += 1
        let current = generation
        // tmux takes a capital letter as it is typed. Ghostty never does, and native Panes use both.
        let query = surfaceSearch() == nil ? findQuery : findQuery.lowercased()
        let submitted = view(.findInPane(step, query: query, target: target, styles: styles())) { [weak self] result in
            guard let self, self.generation == current else { return }
            guard case .success(let output) = result, let status = PaneSearch.Status(output) else {
                // The Pane is gone: the next step starts in the Window's active Pane.
                self.pane = nil
                self.findStatus = .idle
                return
            }
            self.pane = status.pane
            self.total = step == .query ? status.total : status.total ?? self.total
            guard !query.isEmpty else {
                self.findStatus = .idle
                return
            }
            guard status.found, let total = self.total, total > 0 else {
                self.findStatus = status.found ? .idle : .notFound
                return
            }
            self.count(query, status: status, total: total, generation: current)
        }
        if !submitted { findStatus = .idle }
    }

    private func count(_ query: String, status: PaneSearch.Status, total: Int, generation current: Int) {
        let submitted = view(.capturePane(pane: status.pane, fromLine: status.line)) { [weak self] result in
            guard let self, self.generation == current else { return }
            let index = (try? result.get()).map { PaneSearch.index(of: query, in: $0, column: status.column, total: total) } ?? 0
            self.findStatus = .match(index: index, total: total)
        }
        if !submitted { findStatus = .match(index: 0, total: total) }
    }
}
