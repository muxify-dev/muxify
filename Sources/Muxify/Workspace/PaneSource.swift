import Foundation
import MuxifyCore

/// Where native Panes get their layout and bytes, and where their input goes. tmux's control client today; another
/// protocol can take its place. It connects again by itself after its link breaks.
@MainActor
protocol PaneSource: AnyObject {
    /// What this Host's tmux lacks. Known from the first `.layout` on.
    var limits: PaneSourceLimits { get }
    var onEvent: (PaneSourceEvent) -> Void { get set }
    /// Shows `window` in `columns` by `rows` cells: its `.layout`, then a `.screen` for each Pane on the screen, then
    /// their `.output`. Call it again for another size or Window.
    func show(_ window: WindowID, columns: Int, rows: Int)
    /// Types `input` into `pane`, which must be the active one for keys and text. A typed key is `.keys`, so that tmux's
    /// bindings act on it; `.text` is for a paste, which no binding reads. Input keeps its order, also with `select`,
    /// and no key is lost or typed twice when the link breaks.
    func send(_ input: PaneInput, to pane: PaneID)
    /// Makes `pane` the active one.
    func select(_ pane: PaneID)
    /// Types the keys that the Pane holds, and makes it the active one. Nothing happens while the link is down.
    func releaseHeld(_ pane: PaneID)
    /// Throws them away.
    func dropHeld(_ pane: PaneID)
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
    /// The link broke and the source connects again. The next `.layout` says that it is up.
    case linkLost(reason: String?)
    /// The keys that now wait for the human before they go to the Pane, or nil when none does.
    case held(PaneID, HeldKeys?)
    /// A typed key has a binding that draws a tmux screen, so it is not typed: `command` is what a temporary Client runs.
    case screenCommand(String, pane: PaneID)
    case ended(reason: String?)
}

struct HeldKeys: Equatable {
    let reason: KeyOutbox.HoldReason
    let inputs: [PaneInput]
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
