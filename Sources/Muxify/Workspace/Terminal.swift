import AppKit
import MuxifyCore

/// The Terminal of an App Window: the view in the Terminal's place that holds the App Window's own tmux Client. The
/// store reads that Client's name from it to find, move and name the Client, asks whether it ended, gives it Focus, and
/// closes it. In the app it is `NativePanes`; a store test gives a stand-in.
@MainActor
protocol Terminal: NSView {
    /// The name of its Client, such as `client-12`. Nil before the Client has one, and after `close()`.
    var ttyName: String? { get }
    /// Whether its Client ended, or it is closed.
    var processExited: Bool { get }
    /// How its Client ended.
    var clientEnd: AttachmentEnd? { get }
    /// Whether its Client reached tmux and showed a Window.
    var attached: Bool { get }
    /// Where it draws its cells; nil where it cannot say.
    var grid: TerminalGrid? { get }
    /// Makes the view that takes its keys the window's first responder.
    func takeFocus()
    /// Ends its Client and frees what holds it.
    func close()
}

/// What a new Terminal starts with when the store attaches.
struct TerminalLaunch {
    let source: any PaneSource
    /// The Window to show; nil where the source picks one.
    let window: WindowID?
    let delegate: GhosttyRuntimeDelegate
    let scheduler: any Scheduler
}

/// Where an App Window's Terminals come from: Ghostty in the app. A store test gives Terminals that start without
/// Ghostty, so that the store runs as `start()` makes it run in the app.
struct Terminals {
    /// The Terminal's colours, which the App Window's own views follow; nil before the Terminal's Config is read.
    let theme: @MainActor () -> TerminalTheme?
    /// Why no Terminal can start in this app, or nil when one can.
    let failure: @MainActor () -> String?
    /// Makes the Terminal of an attach, or answers nil when it cannot start.
    let make: @MainActor (TerminalLaunch) -> (any Terminal)?

    /// Native Panes on the app's one libghostty.
    static var ghostty: Terminals {
        Terminals(theme: { GhosttyRuntime.shared.theme },
                  failure: { GhosttyRuntime.shared.app == nil ? "libghostty failed to initialize." : nil },
                  make: { NativePanes(source: $0.source, window: $0.window, delegate: $0.delegate, scheduler: $0.scheduler) })
    }
}
