import AppKit
import MuxifyCore

/// A tmux attach Client over native Panes, for the screen that a key binding opens: a prompt, a menu, a popup or a
/// chooser, which only tmux can draw. Its command ends it once the screen is gone (`PaneSource.openScreen`).
@MainActor
final class TemporaryClient {
    let view: TerminalSurfaceView
    private let source: any PaneSource
    private var check: Scheduled?

    /// `type` gets the keys that the source types.
    init?(running command: String, source: any PaneSource, type: @escaping (PaneInput) -> Void, delegate: GhosttyRuntimeDelegate, scheduler: any Scheduler) {
        guard let client = source.openScreen(for: command) else { return nil }
        guard let view = TerminalSurfaceView(io: .program(command: client.invocation.commandLine, workingDirectory: nil),
                                             delegate: delegate, scheduler: scheduler)
        else {
            source.screenClosed()
            return nil
        }
        self.view = view
        self.source = source
        if client.takesKeys { view.typed = type }
        view.userActed = { [weak self] _ in
            // After the Client read the key or the click, which the app cannot see.
            self?.check?.cancel()
            self?.check = scheduler.after(.milliseconds(50)) { self?.source.checkScreen() }
        }
    }

    func close() {
        check?.cancel()
        source.screenClosed()
        view.close()
        view.removeFromSuperview()
    }
}
