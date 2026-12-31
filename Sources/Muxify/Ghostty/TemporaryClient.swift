import AppKit
import GhosttyKit
import IOSurface
import MuxifyCore

/// A tmux attach Client over native Panes, for a screen that only tmux can draw: a prompt, a menu or a popup of a
/// key binding, or a mode of the active Pane, such as copy mode. It ends once the screen is gone
/// (`PaneSource.openScreen`).
@MainActor
final class TemporaryClient {
    let view: TerminalSurfaceView
    private let source: any PaneSource
    private var check: Scheduled?
    private var look: Scheduled?
    /// A Client with no text for this long shows anyway, such as a popup of a program that prints nothing.
    static let textLimit: Duration = .seconds(1)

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
        // It lies over every Pane, and it is empty until tmux has attached and drawn. Clear, it still takes the keys.
        view.alphaValue = 0
        let limit = scheduler.now.addingTimeInterval(Self.textLimit.timeInterval)
        look = scheduler.every(.milliseconds(8)) { [weak self] in
            guard let self, view.showsText || scheduler.now >= limit else { return }
            look?.cancel()
            view.alphaValue = 1
        }
        view.userActed = { [weak self] _ in
            // After the Client read the key or the click, which the app cannot see.
            self?.check?.cancel()
            self?.check = scheduler.after(.milliseconds(50)) { self?.source.checkScreen() }
        }
    }

    func close() {
        check?.cancel()
        look?.cancel()
        source.screenClosed()
        view.close()
        view.removeFromSuperview()
    }
}

extension TerminalSurfaceView {
    /// Whether the picture on the screen shows text. The terminal has its text some frames before the picture does.
    var showsText: Bool {
        guard let surface, let contents = layer?.contents as CFTypeRef?, CFGetTypeID(contents) == IOSurfaceGetTypeID() else { return false }
        let size = ghostty_surface_size(surface)
        return unsafeDowncast(contents, to: IOSurfaceRef.self).showsText(cell: (Int(size.cell_width_px), Int(size.cell_height_px)))
    }
}

extension IOSurfaceRef {
    /// Looks along four lines of pixels in each row of cells. Text changes the colour many times on a line. A picture
    /// from before the text has only areas of one colour and a cursor, which change it a few times.
    func showsText(cell: (width: Int, height: Int)) -> Bool {
        guard cell.width > 0, cell.height > 0, IOSurfaceLock(self, .readOnly, nil) == 0 else { return false }
        defer { IOSurfaceUnlock(self, .readOnly, nil) }
        let base = IOSurfaceGetBaseAddress(self), row = IOSurfaceGetBytesPerRow(self)
        for y in stride(from: 0, to: IOSurfaceGetHeight(self), by: max(1, cell.height / 4)) {
            var changes = 0, last = base.load(fromByteOffset: y * row, as: UInt32.self)
            for x in stride(from: 0, to: IOSurfaceGetWidth(self), by: max(1, cell.width / 8)) {
                let colour = base.load(fromByteOffset: y * row + x * 4, as: UInt32.self)
                if colour != last { changes += 1 }
                if changes > 8 { return true }
                last = colour
            }
        }
        return false
    }
}
