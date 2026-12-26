import Foundation
import MuxifyCore

/// Where native Panes get their layout and bytes. tmux's control client today; another protocol can take its place.
@MainActor
protocol PaneSource: AnyObject {
    /// What this Host's tmux lacks. Known from the first `.layout` on.
    var limits: PaneSourceLimits { get }
    var onEvent: (PaneSourceEvent) -> Void { get set }
    /// Shows `window` in `columns` by `rows` cells: its `.layout`, then a `.screen` for each Pane on the screen, then
    /// their `.output`. Call it again for another size or Window.
    func show(_ window: WindowID, columns: Int, rows: Int)
    /// Ends the source. No event comes after it.
    func close()
}

enum PaneSourceEvent: Equatable {
    /// The Panes on the screen: of a Zoomed Window, the Zoomed one only.
    case layout(WindowLayout, zoomed: PaneID?, active: PaneID)
    /// Replaces all that the Pane's Surface shows.
    case screen(PaneID, Data)
    /// Adds to it.
    case output(PaneID, Data)
    case ended(reason: String?)
}

struct PaneSourceLimits: OptionSet, Equatable {
    let rawValue: Int

    static let noKeyTables = PaneSourceLimits(rawValue: 1 << 0)
    static let noColourReports = PaneSourceLimits(rawValue: 1 << 1)
    static let noCopyMode = PaneSourceLimits(rawValue: 1 << 2)
    static let noFloatingPlaces = PaneSourceLimits(rawValue: 1 << 3)

    init(rawValue: Int) { self.rawValue = rawValue }

    /// The limits of the tmux that names itself `version`, such as `3.2a` or `next-3.9`. A name with no number, such
    /// as `master`, is newer than every release.
    init(version: String) {
        self = []
        guard let match = version.firstMatch(of: /(\d+)\.(\d+)/), let major = Int(match.1), let minor = Int(match.2) else { return }
        for (limit, first) in [(Self.noKeyTables, 4), (.noColourReports, 5), (.noCopyMode, 6), (.noFloatingPlaces, 8)]
        where (major, minor) < (3, first) {
            insert(limit)
        }
    }
}
