import AppKit
import MuxifyCore
import SwiftUI

/// The Terminal of an App Window with native Panes: one Surface for each Pane on the screen, at the place that tmux's
/// layout gives it. A `PaneSource` gives the layout and the bytes and takes the input; tmux owns the layout, and the
/// size in cells that fits here goes to it.
@MainActor
final class NativePanes: NSView, Terminal {
    /// A Surface has its own padding, so this cuts it to the Pane's cells, and neighbours do not cover each other.
    private final class Holder: NSView {
        let surface: TerminalSurfaceView

        init(_ surface: TerminalSurfaceView) {
            self.surface = surface
            super.init(frame: .zero)
            clipsToBounds = true
            addSubview(surface)
        }

        required init?(coder: NSCoder) { fatalError("not supported") }
        override var isFlipped: Bool { true }
    }

    /// The line between two Panes. A drag of it asks tmux to resize a Pane at it.
    private final class Divider: NSView {
        let border: PaneBorder
        var cell = CGSize.zero
        /// Gets how many cells the pointer has moved from where the drag began.
        var drag: ((Int) -> Void)?
        var began: (() -> Void)?
        private var start = CGPoint.zero
        private var moved = 0

        init(_ border: PaneBorder) {
            self.border = border
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
            setAccessibilityIdentifier("pane-divider")
        }

        required init?(coder: NSCoder) { fatalError("not supported") }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            if border.split == .right {
                NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
            } else {
                NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
            }
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: border.split == .right ? .resizeLeftRight : .resizeUpDown)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            moved = 0
            began?()
        }

        override func mouseDragged(with event: NSEvent) {
            let cells = border.split == .right ? (event.locationInWindow.x - start.x) / cell.width
                : (start.y - event.locationInWindow.y) / cell.height
            guard Int(cells.rounded()) != moved else { return }
            moved = Int(cells.rounded())
            drag?(moved)
        }
    }

    let source: any PaneSource
    /// Nil until the source named the Window that tmux picked.
    private(set) var shownWindow: WindowID?
    private weak var runtimeDelegate: GhosttyRuntimeDelegate?
    private let scheduler: any Scheduler
    /// A Surface that shows nothing, of the Terminal's size: it says how many cells fit and where they lie, and its
    /// background is what shows between the Panes.
    private let ruler: TerminalSurfaceView
    private var holders: [PaneID: Holder] = [:]
    private var dividers: [Divider] = []
    private var layoutShown: (layout: WindowLayout, zoomed: PaneID?)?
    private(set) var activePane: PaneID?
    private var sizeShown: (columns: Int, rows: Int)?
    private var held: [PaneID: HeldKeys] = [:]
    private var linkLost: String??
    private var notices: [NSView] = []
    private(set) var screen: TemporaryClient?
    /// The Surface of the `ssh` that signs in to the Host, over all else while it asks. It then stays, hidden, as it
    /// holds the connection.
    private(set) var signIn: TerminalSurfaceView?
    /// The font size bindings that ran, which a new Surface runs too.
    private var fontKeys: [NSEvent] = []
    /// The Interface font size of the App Window, which its notices take: they are not under its SwiftUI root.
    var fontSize: () -> InterfaceFontSize = { InterfaceFontSize() }
    private(set) var clientEnd: AttachmentEnd?
    private var closed = false

    /// The first layout came, so the source's Client is attached.
    var onAttach: () -> Void = {}
    /// The source's Client is gone for good.
    var onEnd: () -> Void = {}
    var onMissing: (PaneSourceLimits, _ version: String) -> Void = { _, _ in }
    /// Says that something could not be done.
    var explain: (_ title: String, _ value: String) -> Void = { _, _ in }

    init?(source: any PaneSource, window: WindowID?, delegate: GhosttyRuntimeDelegate, scheduler: any Scheduler) {
        guard let ruler = TerminalSurfaceView(io: .app(onInput: { _ in }), delegate: delegate, scheduler: scheduler) else { return nil }
        self.source = source
        self.shownWindow = window
        self.runtimeDelegate = delegate
        self.scheduler = scheduler
        self.ruler = ruler
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        ruler.unregisterDraggedTypes()
        ruler.setAccessibilityElement(false)
        addSubview(ruler)
        ruler.frame = bounds
        source.onEvent = { [weak self] in self?.handle($0) }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === ruler ? self : hit
    }

    // MARK: - Terminal

    var ttyName: String? { closed ? nil : source.clientName }
    var processExited: Bool { clientEnd != nil || closed }
    var grid: TerminalGrid? { ruler.grid }
    var attached: Bool { layoutShown != nil }

    /// The Surface of the active Pane.
    var activeSurface: TerminalSurfaceView? { activePane.flatMap { holders[$0]?.surface } }

    /// The search in the active Pane's Surface, or nil when tmux has lines of the Pane that the Surface does not have.
    func search(_ answer: @escaping (SurfaceSearch?) -> Void) {
        guard let pane = activePane, screen == nil else { return answer(nil) }
        source.gaveAllLines(of: pane) { [weak self] all in
            guard all, let self, let surface = holders[pane]?.surface else { return answer(nil) }
            answer(SurfaceSearch(pane, on: surface, isActive: { [weak self] in self?.activePane == pane && self?.screen == nil }))
        }
    }

    func takeFocus() {
        let asking = signIn.flatMap { $0.isHidden ? nil : $0 }
        window?.makeFirstResponder(asking ?? screen?.view ?? activeSurface ?? self)
    }

    func close() {
        guard !closed else { return }
        closed = true
        endScreen()
        signIn?.close()
        source.onEvent = { _ in }
        source.close()
        holders.values.forEach { $0.surface.close() }
        ruler.close()
    }

    /// Ghostty closed one of the Surfaces in here: a temporary Client's and the sign-in's end with their programs, and
    /// no other one closes.
    func surfaceClosed(_ view: TerminalSurfaceView) {
        guard view.processExited else { return }
        if view === screen?.view { return endScreen() }
        guard view === signIn else { return }
        endSignIn()
        source.signInEnded()
    }

    // MARK: - Sign-in

    private func showSignIn(_ invocation: CommandInvocation) {
        endSignIn()
        let focused = hasFocus
        guard let delegate = runtimeDelegate,
              let view = TerminalSurfaceView(io: .program(command: invocation.commandLine, workingDirectory: nil),
                                             delegate: delegate, scheduler: scheduler)
        else { return }
        view.setAccessibilityIdentifier("ssh-sign-in")
        signIn = view
        view.frame = bounds
        addSubview(view)
        showNotices()
        if focused { window?.makeFirstResponder(view) }
    }

    private func endSignIn() {
        guard let view = signIn else { return }
        let focused = window?.firstResponder === view
        signIn = nil
        view.close()
        view.removeFromSuperview()
        if focused { takeFocus() }
    }

    // MARK: - Size

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fit()
    }

    /// Asks the source for the cells that now fit, when they are others than before.
    private func fit() {
        ruler.frame = bounds
        screen?.view.frame = bounds
        signIn?.frame = bounds
        guard !closed, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        place()
        guard let grid = ruler.grid, sizeShown.map({ $0 != (grid.columns, grid.rows) }) ?? true else { return }
        sizeShown = (grid.columns, grid.rows)
        source.show(shownWindow, columns: grid.columns, rows: grid.rows)
    }

    private func show(_ window: WindowID) {
        shownWindow = window
        sizeShown = nil
        fit()
    }

    // MARK: - Events

    private func handle(_ event: PaneSourceEvent) {
        guard !closed else { return }
        switch event {
        case .layout(let layout, let zoomed, let active):
            let first = layoutShown == nil
            linkLost = nil
            apply(layout, zoomed: zoomed, active: active)
            if first { onAttach() }
        case .screen(let pane, let data):
            holders[pane]?.surface.write(screen: data)
        case .output(let pane, let data):
            holders[pane]?.surface.write(data)
        case .linkLost(let reason):
            linkLost = .some(reason)
            showNotices()
        case .held(let pane, let keys):
            held[pane] = keys
            showNotices()
        case .screenCommand(let command, _):
            open(command)
        case .signIn(let invocation):
            showSignIn(invocation)
        case .signedIn:
            guard let signIn else { break }
            let focused = window?.firstResponder === signIn
            signIn.isHidden = true
            showNotices()
            if focused { takeFocus() }
        case .windowChanged(let window):
            show(window)
        case .missing(let limit, let version):
            onMissing(limit, version)
        case .ended(let reason):
            // tmux gives a reason only for an end that it did not mean.
            clientEnd = AttachmentEnd(exitStatus: reason == nil ? 0 : 1, failureMessage: reason ?? "",
                                      shouldReconnect: reason.map(RemoteSSH.isTransportFailure) ?? false, closedSnapshot: nil)
            onEnd()
        }
    }

    private func apply(_ layout: WindowLayout, zoomed: PaneID?, active: PaneID) {
        let focused = hasFocus
        let panes = Set(layout.panes.map(\.id))
        for (pane, holder) in holders where !panes.contains(pane) {
            holder.surface.close()
            holder.removeFromSuperview()
            holders[pane] = nil
            held[pane] = nil
        }
        // In the layout's order, so that a floating Pane lies over the others. A Pane that stays keeps its Surface.
        for pane in layout.panes where holders[pane.id] == nil {
            guard let holder = makeHolder(pane.id) else { continue }
            holders[pane.id] = holder
            addSubview(holder)
        }
        layoutShown = (layout, zoomed)
        activePane = active
        place()
        showNotices()
        if focused, screen == nil { takeFocus() }
    }

    /// Whether this view or the Surface of one of its Panes is where the keys go.
    private var hasFocus: Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return view === self || view === signIn || holders.values.contains { $0.surface === view }
    }

    private func makeHolder(_ pane: PaneID) -> Holder? {
        let source = source
        var report = SurfaceReport()
        guard let delegate = runtimeDelegate,
              let surface = TerminalSurfaceView(io: .app(onInput: { data in
                  for input in report.inputs(data) { source.send(input, to: pane) }
              }), delegate: delegate, scheduler: scheduler)
        else { return nil }
        surface.typed = { source.send($0, to: pane) }
        surface.programsMayCopy = { source.programsMayCopy }
        surface.userActed = { [weak self] event in
            guard let self, event.type == .leftMouseDown, activePane != pane else { return }
            activePane = pane
            source.select(pane)
        }
        surface.ranBinding = { [weak self, weak surface] event in
            guard let self, let surface else { return }
            followFont(of: surface, after: event)
        }
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.group)
        surface.setAccessibilityIdentifier("native-pane")
        fontKeys.forEach { surface.keyDown(with: $0) }
        return Holder(surface)
    }

    /// The Surfaces have one font size, as one Terminal does: a binding that changed it on one runs on the others.
    private func followFont(of surface: TerminalSurfaceView, after event: NSEvent) {
        guard let changed = surface.grid?.cell, changed != ruler.grid?.cell else { return }
        fontKeys.append(event)
        ([ruler] + holders.values.map(\.surface).filter { $0 !== surface }).forEach { $0.keyDown(with: event) }
        fit()
    }

    private func place() {
        guard let (layout, zoomed) = layoutShown, let measured = ruler.grid else { return }
        // By the layout's own size: while another Client holds the Window's size, it shows as a smaller one would.
        let grid = TerminalGrid(columns: layout.columns, rows: layout.rows, cell: measured.cell, origin: measured.origin)
        guard let frames = PaneFrames(layout, zoomed: zoomed, grid: grid) else { return }
        for (pane, holder) in holders {
            let frame = frames[pane: pane]
            holder.isHidden = frame == nil
            guard let frame else { continue }
            holder.frame = frame
            holder.surface.frame = frame.size.padded(by: grid.origin)
        }
        placeDividers(zoomed == nil ? layout : nil, grid: grid)
    }

    private func placeDividers(_ layout: WindowLayout?, grid: TerminalGrid) {
        let borders = layout?.borders ?? []
        if dividers.map(\.border) != borders {
            dividers.forEach { $0.removeFromSuperview() }
            dividers = borders.map(Divider.init)
            dividers.forEach { addSubview($0, positioned: .above, relativeTo: ruler) }
        }
        for divider in dividers {
            let cells = divider.border.cells
            divider.cell = grid.cell
            divider.frame = CGRect(x: grid.origin.x + CGFloat(cells.left) * grid.cell.width,
                                   y: grid.origin.y + CGFloat(cells.top) * grid.cell.height,
                                   width: CGFloat(cells.columns) * grid.cell.width,
                                   height: CGFloat(cells.rows) * grid.cell.height)
            divider.began = { [weak self, weak divider] in
                guard let self, let divider, let layout = layoutShown?.layout else { return }
                // A press on a divider is the Terminal's input, as one on tmux's border line is.
                runtimeDelegate?.ghosttyTerminalInput()
                divider.drag = drag(of: divider.border, in: layout)
            }
        }
    }

    /// What a drag of `border` does: it asks for the size that the Pane at the border had when the drag began, and that
    /// many cells more or fewer. Nil where tmux moves the border by no Pane's size.
    private func drag(of border: PaneBorder, in layout: WindowLayout) -> ((Int) -> Void)? {
        let id: PaneID, sign: Int
        switch border.handle {
        case .before(let pane): (id, sign) = (pane, 1)
        case .after(let pane): (id, sign) = (pane, -1)
        case nil: return nil
        }
        guard let cells = layout.panes.first(where: { $0.id == id })?.cells else { return nil }
        return { [weak self] moved in
            if border.split == .right {
                self?.source.resize(id, columns: max(1, cells.columns + sign * moved), rows: nil)
            } else {
                self?.source.resize(id, columns: nil, rows: max(1, cells.rows + sign * moved))
            }
        }
    }

    // MARK: - The temporary Client

    private func open(_ command: String) {
        guard linkLost == nil else {
            return explain("Not opened", "The link to tmux is down")
        }
        guard screen == nil, let delegate = runtimeDelegate,
              let screen = TemporaryClient(running: command, source: source, type: { [weak self] input in
                  guard let self, let activePane else { return }
                  source.send(input, to: activePane)
              }, delegate: delegate, scheduler: scheduler)
        else { return }
        // The screen takes Focus only from the Panes: the user can have gone elsewhere since the key.
        let focused = hasFocus
        self.screen = screen
        screen.view.frame = bounds
        addSubview(screen.view)
        if focused { window?.makeFirstResponder(screen.view) }
    }

    private func endScreen() {
        guard let screen else { return }
        let focused = window?.firstResponder === screen.view
        self.screen = nil
        screen.close()
        if focused { takeFocus() }
    }

    // MARK: - Notices

    private func showNotices() {
        notices.forEach { $0.removeFromSuperview() }
        notices = []
        // The sign-in says what it asks for.
        if signIn?.isHidden == false { return }
        if case .some(let reason) = linkLost {
            add(NativePaneNotice(title: "Connecting to tmux again…", detail: reason, id: "native-link-lost"), over: bounds)
        }
        for (pane, keys) in held {
            guard let holder = holders[pane], !holder.isHidden else { continue }
            add(NativePaneNotice(title: "Not typed yet: \(keys.summary)", detail: keys.reason.words, id: "native-held",
                                 send: linkLost == nil ? { [weak self] in self?.source.releaseHeld(pane) } : nil,
                                 drop: { [weak self] in self?.source.dropHeld(pane) }),
                over: holder.frame)
        }
    }

    private func add(_ notice: NativePaneNotice, over frame: CGRect) {
        let view = NSHostingView(rootView: notice.environment(\.interfaceFontSize, fontSize()))
        view.sizingOptions = [.intrinsicContentSize]
        let size = view.fittingSize
        view.frame = CGRect(x: frame.midX - min(size.width, frame.width) / 2, y: max(frame.minY, frame.maxY - size.height),
                            width: min(size.width, frame.width), height: size.height)
        addSubview(view)
        notices.append(view)
    }

    /// While the active Pane holds keys, ⌘↩ types them and ⌘⌫ throws them away, before the Pane and the menus get the
    /// shortcut. AppKit offers it to every view of the window, so only with Focus here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if hasFocus, let activePane, held[activePane] != nil,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            if event.keyCode == 36, linkLost == nil {
                source.releaseHeld(activePane)
                return true
            }
            if event.keyCode == 51 {
                source.dropHeld(activePane)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private extension CGSize {
    /// The frame, within a view of this size, of a Surface whose cells fill that view: `padding` lies outside it.
    func padded(by padding: CGPoint) -> CGRect {
        // Half a point more, so that rounding to pixels does not cost a column.
        CGRect(x: -padding.x, y: -padding.y, width: width + 2 * padding.x + 0.5, height: height + 2 * padding.y + 0.5)
    }
}

private extension HeldKeys {
    var summary: String {
        let parts = inputs.map { input in
            switch input {
            case .keys(let keys): keys.map(\.name).joined(separator: " ")
            case .text(let text): text
            case .mouse: "a mouse report"
            }
        }
        let all = parts.joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
        return all.count > 60 ? all.prefix(60) + "…" : all
    }
}

private extension KeyOutbox.HoldReason {
    var words: String {
        switch self {
        case .notTyped: "tmux did not type them"
        case .riskyKeys: "They can run a command"
        case .tooOld: "They are old"
        case .programChanged: "The Pane runs another program now"
        case .unwitnessed: "The link broke before tmux said what the Pane runs"
        case .numberWentBack: "Nothing says whether the last keys arrived"
        }
    }
}

/// What shows in a Pane's place while its input or its link waits.
private struct NativePaneNotice: View {
    let title: String
    let detail: String?
    let id: String
    var send: (() -> Void)?
    var drop: (() -> Void)?
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(fontSize.font(12, weight: .medium))
                    .lineLimit(2)
                    .accessibilityIdentifier("\(id)-text")
                if let detail {
                    Text(detail)
                        .font(fontSize.font(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            if let send {
                Button("Send ⌘↩", action: send).accessibilityIdentifier("\(id)-send")
            }
            if let drop {
                Button("Drop ⌘⌫", action: drop).accessibilityIdentifier("\(id)-drop")
            }
        }
        .font(fontSize.font(12))
        .controlSize(fontSize.systemControlSize)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
        .padding(8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}
