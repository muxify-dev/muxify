import AppKit
import MuxifyCore

/// The Terminal of an App Window: the view in the Terminal's place that runs the App Window's own tmux Client. The
/// store reads that Client's tty from it to find, move and name the Client, asks whether its program still runs, gives
/// it Focus, and closes it. In the app it is Ghostty's `TerminalSurfaceView`; a store test gives a stand-in.
@MainActor
protocol Terminal: NSView {
    /// The tty of the Client that it runs, such as `/dev/ttys012`. Nil before the Client has one, and after `close()`.
    var ttyName: String? { get }
    /// Whether the program that it runs has ended.
    var processExited: Bool { get }
    /// How its Client ended, where the Terminal itself knows, as with native Panes; the link says it for every other one.
    var clientEnd: AttachmentEnd? { get }
    /// Where it draws its cells; nil where it cannot say.
    var grid: TerminalGrid? { get }
    /// Whether tmux's status line takes rows of the grid.
    var drawsStatusLine: Bool { get }
    /// Makes the view that takes its keys the window's first responder.
    func takeFocus()
    /// It shows again after a time away: finds out whether its Client still answers.
    func check()
    /// Ends the program that it runs, if it still runs, and frees what holds it.
    func close()
}

/// What a new Terminal starts with when the store attaches.
struct TerminalLaunch {
    /// The shell command that attaches the Client, as the link makes it.
    let command: String
    /// The folder that the command starts in; nil starts it in the home folder.
    let workingDirectory: String?
    let delegate: GhosttyRuntimeDelegate
    let scheduler: any Scheduler
    /// Set with native Panes on: the Terminal then draws `window`'s Panes from `source`, and runs no `command`.
    var panes: (source: any PaneSource, window: WindowID?)? = nil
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

    /// A Ghostty surface for each attach, on the app's one libghostty.
    static var ghostty: Terminals {
        Terminals(theme: { GhosttyRuntime.shared.theme },
                  failure: { GhosttyRuntime.shared.app == nil ? "libghostty failed to initialize." : nil },
                  make: { launch in
                      if let panes = launch.panes {
                          return NativePanes(source: panes.source, window: panes.window, delegate: launch.delegate,
                                             scheduler: launch.scheduler)
                      }
                      return TerminalSurfaceView(io: .program(command: launch.command, workingDirectory: launch.workingDirectory),
                                          delegate: launch.delegate, scheduler: launch.scheduler)
                  })
    }
}

extension TerminalSurfaceView: Terminal {
    var clientEnd: AttachmentEnd? { nil }
    var drawsStatusLine: Bool { true }
    func takeFocus() { window?.makeFirstResponder(self) }
    /// Its Client draws on it without being asked, and SSH ends when its link is dead.
    func check() {}
}
