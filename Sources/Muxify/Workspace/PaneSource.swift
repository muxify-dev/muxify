import Foundation
import MuxifyCore

/// Where native Panes get their layout and bytes, and where their input goes. tmux's control client today; another
/// protocol can take its place. It connects again by itself after its link breaks.
@MainActor
protocol PaneSource: AnyObject {
    /// What this Host's tmux lacks. Known from the first `.layout` on.
    var limits: PaneSourceLimits { get }
    var onEvent: (PaneSourceEvent) -> Void { get set }
    /// The Environment's name, for the Diagnostics log.
    var name: String { get }
    /// Gets what the source reads of a Pane, before anything acts on it.
    var onRecord: (PaneID, PaneRecorder.Event) -> Void { get set }
    /// The SSH master can carry other channels before the control Client attaches.
    var onMasterReady: () -> Void { get set }
    var onReconnect: () -> Void { get set }
    func split(_ command: ViewCommand) async throws -> String
    /// Shows `window` in `columns` by `rows` cells: its `.layout`, then a `.screen` for each Pane on the screen, then
    /// their `.output`. Call it again for another size or Window. With no `window`, as at a first call for a server
    /// whose Windows the app has not read, a `.windowChanged` names the one that tmux picks.
    func show(_ window: WindowID?, columns: Int, rows: Int)
    /// Hold input until the owner shows the active Pane's first drawing. A new pick cancels the last one.
    func beginSwitch(to window: WindowID?)
    func sendDuringSwitch(_ input: PaneInput)
    func finishSwitch(on pane: PaneID)
    func cancelSwitch()
    /// Types `input` into `pane`, which must be the active one for keys and text. A typed key is `.keys`, so that tmux's
    /// bindings act on it. A paste bypasses bindings. After a break, only safe queues go again.
    func send(_ input: PaneInput, to pane: PaneID)
    /// Makes `pane` the active one.
    func select(_ pane: PaneID)
    /// The source's own Client, as `#{client_name}` gives it. Nil until it attached.
    var clientName: String? { get }
    /// Whether the screen that a Pane shows now came with all the lines that tmux keeps of it.
    func gaveAllLines(of pane: PaneID, _ answer: @escaping (Bool) -> Void)
    /// The text that tmux has of the Pane's screen. It comes after the `.output` of all that is in it, and before the rest.
    func readText(of pane: PaneID, _ answer: @escaping (Result<String, PaneRecordingError>) -> Void)
    /// Whether a program in a Pane may write the clipboard.
    var programsMayCopy: Bool { get }
    /// Asks tmux for `columns` or `rows` of a Pane. A `.layout` follows.
    func resize(_ pane: PaneID, columns: Int?, rows: Int?)

    /// Starts a tmux screen: the Client that runs `command`, a binding's, on the shown Window draws the screen that
    /// `command` opens, and ends itself once the screen is gone. The source follows it to another Session, and `send`
    /// gives it the keys typed into the active Pane, until the screen is gone. Nil with no Window.
    func openScreen(for command: String) -> ScreenClient?
    /// That Client ended, or never ran.
    func screenClosed()
    /// The user gave that Client a click, which can have closed its menu.
    func checkScreen()
    /// Finds out whether the source's Client still answers, as when its Panes show again after a time away.
    func check()
    func didWake()
    func tryNow()
    /// Ends the source. No event comes after it.
    func close()
}

struct ScreenClient {
    let invocation: CommandInvocation
    /// Its keys go through `PaneSource.send`. False for a popup, whose keys its terminal takes.
    let takesKeys: Bool
}

enum PaneSourceEvent: Equatable {
    /// The Panes on the screen: of a Zoomed Window, the Zoomed one only.
    case layout(WindowLayout, zoomed: PaneID?, active: PaneID)
    /// Replaces all that the Pane's Surface shows.
    case screen(PaneID, Data)
    /// The Pane has waited for a `.screen` for a time that a human notices, and still waits. `reason`: why the last read
    /// gave none, if one failed.
    case screenLate(PaneID, reason: String?)
    /// Adds to it.
    case output(PaneID, Data)
    /// The Client now shows this Window: a binding, or a `switch-client` of the app, moved it. The owner answers
    /// with `show`.
    case windowChanged(WindowID)
    /// tmux says that the requested Window is gone.
    case layoutFailed(WindowID)
    /// Input that expired or lost its destination before the active Pane appeared.
    case switchInputDropped(Int)
    /// The user did something that this tmux, which names itself `version`, cannot do.
    case missing(PaneSourceLimits, version: String)
    /// tmux has not answered for some time, or answers again. After more time the source takes the link as broken.
    case silent(Bool)
    /// The link broke and the source connects again. The next `.layout` says that it is up.
    case linkLost(reason: String?)
    case reconnecting(host: String)
    case refused(host: String, cause: DisconnectCause)
    case dropped(DroppedInput)
    /// A typed key has a binding that draws a tmux screen, so it is not typed: `command` is what a temporary Client runs.
    case screenCommand(String, pane: PaneID)
    case ended(reason: String?)
}

struct PaneSourceLimits: OptionSet, Equatable {
    let rawValue: Int

    static let noSplitGuard = PaneSourceLimits(rawValue: 1 << 2)
    static let noKeyTables = PaneSourceLimits(rawValue: 1 << 0)
    static let noColourReports = PaneSourceLimits(rawValue: 1 << 1)
    static let noFloatingPlaces = PaneSourceLimits(rawValue: 1 << 3)
    /// tmux runs a key of `send-keys -K` after the commands that it already has, not before the next one.
    static let lateKeys = PaneSourceLimits(rawValue: 1 << 4)
    /// Before tmux 3.7, a key of `send-keys -K` never reaches an open menu, and before 3.8 one after a menu can be lost.
    static let noMenus = PaneSourceLimits(rawValue: 1 << 5)

    init(rawValue: Int) { self.rawValue = rawValue }

    /// The limits of the tmux that names itself `version`, such as `3.2a` or `next-3.9`. A name with no number, such
    /// as `master`, is newer than every release.
    init(version: String) {
        self = []
        guard let match = version.firstMatch(of: /(\d+)\.(\d+)/), let major = Int(match.1), let minor = Int(match.2) else { return }
        for (limit, first) in [(Self.noSplitGuard, 2), (.noKeyTables, 4), (.noColourReports, 5), (.noFloatingPlaces, 8),
                               (.lateKeys, 8), (.noMenus, 8)]
        where (major, minor) < (3, first) {
            insert(limit)
        }
    }
}
