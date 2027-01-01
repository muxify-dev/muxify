import AppKit
import GhosttyKit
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
        let recorder: PaneRecorder
        let animation: PaneLoading.Sequence
        private var picture = PanePicture(limit: NativePanes.switchLimit)
        var generation: Int { picture.generation }
        var drawn: Bool { picture.state == .live }
        private var expiry: Scheduled?
        var cover: NSView?
        /// Where the M is centred, in this view's coordinates; nil for the Pane itself.
        var loadingArea: CGRect? {
            didSet { placeLoading() }
        }
        /// Over the cover too, so that a Pane that loads or changes its size keeps its fade.
        let fade = PaneFade()

        func resize(_ rect: CGRect, to cells: CellRect, scheduler: any Scheduler) {
            let contents = cover == nil ? surface.layer?.contents : nil
            switch picture.resize(columns: cells.columns, rows: cells.rows, canKeepPicture: contents != nil) {
            case .unchanged: break
            case .load: showLoading()
            case .keep(let limit):
                // Ghostty presents an IOSurface. Keep its original bounds while the new grid fills.
                let snapshot = NSView(frame: surface.frame)
                snapshot.identifier = .init("native-last-picture")
                snapshot.layer = CALayer()
                snapshot.wantsLayer = true
                snapshot.layer?.contentsScale = surface.layer?.contentsScale ?? 1
                snapshot.layer?.contents = contents
                snapshot.layer?.contentsGravity = .topLeft
                cover = snapshot
                addSubview(snapshot, positioned: .below, relativeTo: fade)
                surface.alphaValue = 0
                expiry = scheduler.after(limit) { [weak self] in
                    guard let self, picture.expired() else { return }
                    showLoading()
                }
            }
            surface.frame = rect
        }

        func showLoading() {
            expiry?.cancel()
            if cover is PaneLoading { return }
            cover?.removeFromSuperview()
            let placeholder = PaneLoading(frame: bounds, sequence: animation)
            cover = placeholder
            addSubview(placeholder, positioned: .below, relativeTo: fade)
            placeLoading()
        }

        private func placeLoading() {
            guard let loading = cover as? PaneLoading else { return }
            loading.frame = bounds
            loading.area = loadingArea.map { loading.convert($0, from: self) }
        }

        func uncover(generation: Int) -> Bool {
            guard picture.didDraw(generation: generation) else { return false }
            expiry?.cancel()
            // The Surface can take input as soon as it draws, even under the last frames of the M.
            let wait = cover is PaneLoading ? animation.remaining : .zero
            if wait > .zero {
                expiry = animation.scheduler.after(wait) { [weak self] in
                    guard let self, self.generation == generation, drawn else { return }
                    removeCover()
                }
            } else {
                removeCover()
            }
            return true
        }

        private func removeCover() {
            cover?.removeFromSuperview()
            cover = nil
            surface.alphaValue = 1
        }

        func expose(_ visible: Bool) {
            alphaValue = visible ? 1 : 0
            surface.setAccessibilityElement(visible)
            surface.setAccessibilityIdentifier(visible ? "native-pane" : "")
        }

        /// Its layers, with a cover or a fade that is over the Surface.
        func png() -> Data? {
            let scale = window?.backingScaleFactor ?? 2
            guard let layer, let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext
            else { return nil }
            context.scaleBy(x: scale, y: scale)
            // `render` draws the layer of a flipped view upside down.
            if isFlipped {
                context.translateBy(x: 0, y: bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            layer.render(in: context)
            return bitmap.representation(using: .png, properties: [:])
        }

        func dispose() {
            expiry?.cancel()
            surface.close()
            removeFromSuperview()
        }

        init(_ surface: TerminalSurfaceView, recorder: PaneRecorder, animation: PaneLoading.Sequence) {
            self.recorder = recorder
            self.animation = animation
            self.surface = surface
            super.init(frame: .zero)
            clipsToBounds = true
            addSubview(surface)
            addSubview(fade)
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
    static let switchLimit: Duration = .milliseconds(250)
    private var presentation = PaneSwitch(limit: NativePanes.switchLimit)
    private var phase: PaneSwitch.Phase { presentation.phase }
    var isSwitching: Bool { presentation.waiting }
    var onReveal: (WindowID?) -> Void = { _ in }
    var onDrawn: (WindowID?) -> Void = { _ in }
    private var previous: [Holder] = []
    private var deadline: Scheduled?
    private(set) var confirmedClientWindow: WindowID?
    private var nextSize: Scheduled?
    private var loading: PaneLoading?
    private var animation: PaneLoading.Sequence
    private var completions: [(Bool) -> Void] = []
    private var lost = Loss()
    private var dividers: [Divider] = []
    private var layoutShown: (layout: WindowLayout, zoomed: PaneID?)?
    private(set) var activePane: PaneID? {
        get { observed.activePane }
        set { if observed.activePane != newValue { observed.activePane = newValue } }
    }
    private let observed = Observed()
    /// What SwiftUI follows: the Chat Views over the Panes fade with them.
    @Observable
    final class Observed {
        fileprivate(set) var activePane: PaneID?
    }
    private var sizing = WindowSizing(interval: NativePanes.switchLimit)
    private var dropped: [PaneID: Loss] = [:]
    private struct Loss {
        var keys = 0
        var paste = false
        var expiry: Scheduled?

        var title: String {
            var words: [String] = []
            if keys == 1 { words.append("1 key was not sent. Type it again.") }
            if keys > 1 { words.append("\(keys) keys were not sent. Type them again.") }
            if paste { words.append("A paste was not sent. Paste it again.") }
            return words.joined(separator: " ")
        }
    }
    /// The Panes that wait for their screen for too long, each with why its last read failed.
    private var late: [PaneID: String?] = [:]
    private var link = Link.up
    private enum Link: Equatable {
        case up, silent, suspect, reconnecting(String), refused(String, DisconnectCause)

        var isLost: Bool {
            switch self {
            case .up, .silent: false
            case .suspect, .reconnecting, .refused: true
            }
        }
    }
    private var notices: [NSView] = []
    private(set) var screen: TemporaryClient?
    /// The font size bindings that ran, which a new Surface runs too.
    private var fontKeys: [NSEvent] = []
    /// The Interface font size of the App Window, which its notices take: they are not under its SwiftUI root.
    var fontSize: () -> InterfaceFontSize = { InterfaceFontSize() }
    /// How much of each Pane but the active one stays visible. The Panes follow what it reads.
    var inactiveOpacity: () -> AppearanceOpacity = { .full } {
        didSet { followFade() }
    }
    private var fade = (opacity: AppearanceOpacity.full, background: NSColor.textBackgroundColor)
    private(set) var clientEnd: AttachmentEnd?
    private var closed = false

    /// The Client attached or moved without a pending pick.
    var onClientMove: () -> Void = {}
    var waitsForLaunchTopic: () -> Bool = { false }
    /// The source's Client is gone for good.
    var onEnd: () -> Void = {}
    var openConfig: () -> Void = {}
    var signIn: () -> Void = {}
    var onMissing: (PaneSourceLimits, _ version: String) -> Void = { _, _ in }
    /// Says that something could not be done.
    var explain: (_ title: String, _ value: String) -> Void = { _, _ in }

    init?(source: any PaneSource, window: WindowID?, delegate: GhosttyRuntimeDelegate, scheduler: any Scheduler) {
        var report = SurfaceReport()
        guard let ruler = TerminalSurfaceView(io: .app(onInput: { data in
            for input in report.inputs(data) { source.sendDuringSwitch(input) }
        }), delegate: delegate, scheduler: scheduler) else { return nil }
        self.source = source
        self.shownWindow = window
        self.runtimeDelegate = delegate
        self.scheduler = scheduler
        self.ruler = ruler
        animation = PaneLoading.Sequence(scheduler: scheduler)
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        ruler.typed = { source.sendDuringSwitch($0) }
        ruler.unregisterDraggedTypes()
        ruler.setAccessibilityElement(false)
        addSubview(ruler)
        ruler.frame = bounds
        source.onEvent = { [weak self] in self?.handle($0) }
        source.onRecord = { [weak self] pane, event in self?.holders[pane]?.recorder.record(event) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let hit, previous.contains(where: { hit.isDescendant(of: $0) }) { return self }
        return hit === ruler ? self : hit
    }

    // MARK: - Terminal

    var ttyName: String? { closed ? nil : source.clientName }
    var processExited: Bool { clientEnd != nil || closed }
    var grid: TerminalGrid? { ruler.grid }
    var drawsStatusLine: Bool { false }

    /// The Surface of the active Pane.
    var activeSurface: TerminalSurfaceView? { activePane.flatMap { holders[$0]?.surface } }

    /// Where the active Pane is.
    var activeFrame: CGRect? { activePane.flatMap { holders[$0]?.frame } }

    /// The search in the active Pane's Surface, or nil when tmux has lines of the Pane that the Surface does not have.
    func search(_ answer: @escaping (SurfaceSearch?) -> Void) {
        guard let pane = activePane, screen == nil else { return answer(nil) }
        source.gaveAllLines(of: pane) { [weak self] all in
            guard all, let self, let surface = holders[pane]?.surface else { return answer(nil) }
            answer(SurfaceSearch(pane, on: surface, isActive: { [weak self] in self?.activePane == pane && self?.screen == nil }))
        }
    }

    /// The active Pane's recording, with what tmux and Ghostty have on the screen at the same point of the output. No
    /// answer comes when the Pane goes away first.
    func recording(_ answer: @escaping (PaneRecording) -> Void) {
        guard let pane = activePane, let holder = holders[pane] else { return }
        // The picture first: it is what the user saw.
        let picture = holder.png()
        source.readText(of: pane) { [weak holder] text in
            holder?.surface.readScreen { [weak holder] screen in
                guard let holder, let size = holder.surface.surface.map(ghostty_surface_size) else { return }
                answer(PaneRecording(pane: pane.rawValue, entries: holder.recorder.entries, tmux: text, ghostty: screen,
                                     columns: Int(size.columns), rows: Int(size.rows), picture: picture))
            }
        }
    }

    func takeFocus() {
        let target = phase == .staging || activeSurface == nil ? ruler : activeSurface
        window?.makeFirstResponder(screen?.view ?? target ?? self)
    }

    @objc private func woke() { source.didWake() }

    func check() { source.check() }

    func close() {
        guard !closed else { return }
        cancelSwitch()
        lost.expiry?.cancel()
        nextSize?.cancel()
        loading?.removeFromSuperview()
        closed = true
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        dropped.values.forEach { $0.expiry?.cancel() }
        dropped.removeAll()
        endScreen()
        source.onEvent = { _ in }
        source.onRecord = { _, _ in }
        source.close()
        holders.values.forEach { $0.dispose() }
        ruler.close()
    }

    /// Ghostty closed one of the Surfaces in here: a temporary Client's ends with its program, and no other one closes.
    func surfaceClosed(_ view: TerminalSurfaceView) {
        guard view === screen?.view, view.processExited else { return }
        endScreen()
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
        guard !closed, window != nil, bounds.width > 0, bounds.height > 0 else { return }
        if phase == .initial, deadline == nil { startDeadline() }
        loading?.frame = bounds
        place()
        guard let grid = ruler.grid else { return }
        switch sizing.fit(columns: grid.columns, rows: grid.rows) {
        case .none: return
        case .open: break
        case .resize(let interval):
            nextSize = scheduler.after(interval) { [weak self] in
                self?.sizing.elapsed()
                self?.nextSize = nil
                self?.fit()
            }
        }
        source.show(shownWindow, columns: grid.columns, rows: grid.rows)
    }

    func prepareForAttach() { source.beginSwitch(to: shownWindow) }

    func show(_ window: WindowID, completion: ((Bool) -> Void)? = nil) {
        guard !closed else { completion?(false); return }
        if window == shownWindow, phase != .cancelled {
            if let completion {
                if layoutShown == nil { completions.append(completion) }
                else { completion(true) }
            }
            return
        }
        if window == shownWindow, phase == .cancelled {
            _ = presentation.handle(.pick)
            source.beginSwitch(to: window)
            if let completion {
                if layoutShown == nil { completions.append(completion) }
                else { completion(true) }
            }
            startDeadline()
            updatePicture()
            fit()
            return
        }
        let focused = hasFocus
        complete(false)
        if let completion { completions.append(completion) }
        endScreen()
        source.beginSwitch(to: window)
        present(.pick)
        dividers.forEach { $0.removeFromSuperview() }
        dividers = []
        holders = [:]
        layoutShown = nil
        activePane = nil
        late = [:]
        loading?.removeFromSuperview()
        loading = nil
        animation = PaneLoading.Sequence(scheduler: scheduler)
        shownWindow = window
        sizing = WindowSizing(interval: Self.switchLimit)
        nextSize?.cancel()
        nextSize = nil
        startDeadline()
        if focused { takeFocus() }
        fit()
    }

    private func complete(_ success: Bool) {
        let callbacks = completions
        completions = []
        callbacks.forEach { $0(success) }
    }

    private func startDeadline() {
        deadline?.cancel()
        deadline = scheduler.after(presentation.limit) { [weak self] in
            self?.present(.deadline)
            self?.updatePicture()
        }
    }

    func cancelSwitch() { present(.cancel) }

    private func present(_ event: PaneSwitch.Event) {
        for action in presentation.handle(event) {
            switch action {
            case .dimOld:
                previous = Array(holders.values)
                previous.forEach { $0.alphaValue = 0.5 }
            case .discardStaged:
                holders.values.forEach { $0.dispose() }
            case .reveal:
                reveal()
            case .releaseInput(let pane):
                source.finishSwitch(on: pane)
            case .drawn:
                onDrawn(shownWindow)
            case .cancel:
                deadline?.cancel()
                source.cancelSwitch()
                previous.forEach { $0.dispose() }
                previous = []
                complete(false)
            }
        }
    }

    private func reveal() {
        deadline?.cancel()
        deadline = nil
        previous.forEach { $0.dispose() }
        previous = []
        dividers.forEach { $0.alphaValue = 1; $0.setAccessibilityElement(true) }
        if layoutShown == nil {
            let placeholder = PaneLoading(frame: bounds, sequence: animation)
            addSubview(placeholder)
            loading = placeholder
        }
        for holder in holders.values {
            holder.expose(true)
            if !holder.drawn, holder.cover == nil { holder.showLoading() }
        }
        showNotices()
        if hasFocus { takeFocus() }
        onReveal(shownWindow)
    }

    private func updatePicture() {
        guard let activePane else { return }
        let ready = holders.values.filter { !$0.isHidden }.allSatisfy(\.drawn)
        present(.progress(active: activePane, drawn: holders[activePane]?.drawn == true, allVisibleDrawn: ready))
    }

    // MARK: - Events

    private func handle(_ event: PaneSourceEvent) {
        guard !closed else { return }
        switch event {
        case .layout(let layout, let zoomed, let active):
            let moved = confirmedClientWindow != shownWindow && completions.isEmpty
            confirmedClientWindow = shownWindow
            link = .up
            apply(layout, zoomed: zoomed, active: active)
            complete(true)
            if moved { onClientMove() }
            updatePicture()
        case .layoutFailed(let window):
            guard window == shownWindow else { return }
            source.cancelSwitch()
            complete(false)
            present(.deadline)
        case .switchInputDropped(let count):
            lost.keys += count
            lost.expiry?.cancel()
            lost.expiry = scheduler.after(.seconds(6)) { [weak self] in
                self?.lost = Loss()
                self?.showNotices()
            }
            showNotices()
        case .screen(let pane, let data):
            guard let holder = holders[pane] else { return }
            let generation = holder.generation
            holder.surface.write(screen: data) { [weak self, weak holder] in
                guard let self, let holder, holders[pane] === holder, holder.uncover(generation: generation) else { return }
                updatePicture()
            }
            if late.removeValue(forKey: pane) != nil { showNotices() }
        case .screenLate(let pane, let reason):
            late[pane] = .some(reason)
            showNotices()
        case .output(let pane, let data):
            holders[pane]?.surface.write(data)
        case .silent(let isSilent):
            link = isSilent ? .silent : .up
            showNotices()
        case .linkLost:
            link = .suspect
            showNotices()
        case .reconnecting(let host):
            link = .reconnecting(host)
            showNotices()
        case .refused(let host, let cause):
            link = .refused(host, cause)
            showNotices()
        case .dropped(let input):
            let pane = input.pane
            var loss = dropped[pane] ?? Loss()
            switch input.what {
            case .keys(let count): loss.keys += count
            case .paste: loss.paste = true
            }
            loss.expiry?.cancel()
            loss.expiry = scheduler.after(.seconds(6)) { [weak self] in
                self?.dropped[pane] = nil
                self?.showNotices()
            }
            dropped[pane] = loss
            showNotices()
        case .screenCommand(let command, _):
            open(command)
        case .windowChanged(let window):
            // The control Client already moved. A Host read can arrive before the new layout.
            confirmedClientWindow = window
            // A remote Client can attach to a Session below the Bench while its Board loads.
            if shownWindow == nil, waitsForLaunchTopic() { onClientMove(); return }
            show(window)
            onClientMove()
        case .missing(let limit, let version):
            onMissing(limit, version)
        case .ended(let reason):
            // tmux gives a reason only for an end that it did not mean.
            clientEnd = AttachmentEnd(exitStatus: reason == nil ? 0 : 1, failureMessage: reason ?? "",
                                      shouldReconnect: false, closedSnapshot: nil)
            onEnd()
        }
    }

    private func apply(_ layout: WindowLayout, zoomed: PaneID?, active: PaneID) {
        let focused = hasFocus
        let panes = Set(layout.panes.map(\.id))
        for (pane, holder) in holders where !panes.contains(pane) {
            holder.dispose()
            holders[pane] = nil
            late[pane] = nil
        }
        // In the layout's order, so that a floating Pane lies over the others. A Pane that stays keeps its Surface.
        for pane in layout.panes where holders[pane.id] == nil {
            guard let holder = makeHolder(pane.id) else { continue }
            holder.expose(phase != .staging)
            holders[pane.id] = holder
            addSubview(holder)
        }
        layoutShown = (layout, zoomed)
        activePane = active
        place()
        showFades()
        loading?.removeFromSuperview()
        loading = nil
        showNotices()
        if focused, screen == nil { takeFocus() }
    }

    /// Whether this view or the Surface of one of its Panes is where the keys go.
    private var hasFocus: Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return view === self || view === ruler || holders.values.contains { $0.surface === view }
    }

    private func makeHolder(_ pane: PaneID) -> Holder? {
        let source = source
        let recorder = PaneRecorder(name: PaneRecorder.Name(environment: source.name, pane: pane.rawValue))
        var report = SurfaceReport()
        guard let delegate = runtimeDelegate,
              let surface = TerminalSurfaceView(io: .app(onInput: { data in
                  for input in report.inputs(data) { source.send(input, to: pane) }
              }), delegate: delegate, scheduler: scheduler, recorder: recorder)
        else { return nil }
        surface.typed = {
            recorder.record(.key)
            source.send($0, to: pane)
        }
        surface.programsMayCopy = { source.programsMayCopy }
        surface.userActed = { [weak self] event in
            guard let self, event.type == .leftMouseDown, activePane != pane else { return }
            showActive(pane)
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
        return Holder(surface, recorder: recorder, animation: animation)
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
        let none = StatusRows(above: 0, below: 0)
        guard let frames = PaneFrames(layout, zoomed: zoomed, statusRows: none, grid: grid) else { return }
        // One Pane takes over from the M of the whole Terminal, which must not move then. Its cells do not fill the
        // Terminal, so its own centre is higher and more to the left.
        let isOnlyPane = zoomed != nil || layout.panes.count == 1
        for (pane, holder) in holders {
            let frame = frames[pane: pane]
            holder.isHidden = frame == nil
            guard let frame else { continue }
            holder.frame = frame
            holder.fade.frame = holder.bounds
            holder.loadingArea = isOnlyPane ? holder.convert(bounds, from: self) : nil
            guard let placed = layout.panes.first(where: { $0.id == pane }) else { continue }
            let cells = zoomed == pane ? CellRect(left: 0, top: 0, columns: layout.columns, rows: layout.rows) : placed.cells
            holder.resize(frame.size.padded(by: grid.origin), to: cells, scheduler: scheduler)
            if phase != .staging, !holder.drawn, holder.cover == nil { holder.showLoading() }
        }
        placeDividers(zoomed == nil ? layout : nil, grid: grid)
    }

    /// Reads the setting and the theme for the Pane fade: now, and again each time one of them changes.
    private func followFade() {
        fade = withObservationTracking {
            (inactiveOpacity(), GhosttyRuntime.shared.theme?.background ?? .textBackgroundColor)
        } onChange: { [weak self] in
            // Called before the change is stored: read the new value on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.closed else { return }
                    self.followFade()
                }
            }
        }
        showFades()
    }

    /// Shows `pane` as the active one before tmux answers: after a click on it or on the Chat View over it, and again when
    /// tmux could not select the Pane clicked after it.
    func showActive(_ pane: PaneID) {
        guard holders[pane] != nil else { return }
        activePane = pane
        showFades()
    }

    private func showFades() {
        guard let (layout, zoomed) = layoutShown else { return }
        for (pane, holder) in holders {
            let clear = pane == activePane || pane == zoomed || layout.panes.count == 1
            holder.fade.show(clear ? .full : fade.opacity, over: fade.background)
        }
    }

    private func placeDividers(_ layout: WindowLayout?, grid: TerminalGrid) {
        let borders = layout?.borders ?? []
        if dividers.map(\.border) != borders {
            dividers.forEach { $0.removeFromSuperview() }
            dividers = borders.map(Divider.init)
            dividers.forEach { addSubview($0, positioned: .above, relativeTo: ruler) }
        }
        for divider in dividers {
            divider.alphaValue = phase == .staging ? 0 : 1
            divider.setAccessibilityElement(phase != .staging)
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
        guard !link.isLost else {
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
        var free = bounds
        switch link {
        case .up, .suspect: break
        case .silent:
            free.size.height -= add(NativePaneNotice(title: "tmux does not answer", detail: "Muxify connects again if this lasts",
                                                     id: "native-link-silent"), over: free)
        case .reconnecting(let host):
            free.size.height -= add(NativePaneNotice(title: "Reconnecting to \(host)", detail: nil, id: "native-link-lost",
                                                      retry: { [weak self] in self?.source.tryNow() }), over: free)
        case .refused(let host, let cause):
            let interactive = cause.kind == .hostKey || cause.kind == .authentication
            free.size.height -= add(NativePaneNotice(title: "Cannot connect to \(host)", detail: cause.detail,
                                                      id: "native-link-refused", retry: { [weak self] in self?.source.tryNow() },
                                                      repair: interactive ? ("Sign in with SSH", signIn) : ("Open Config", openConfig)), over: free)
        }
        if lost.keys > 0 {
            free.size.height -= add(NativePaneNotice(title: lost.title, detail: nil, id: "native-dropped"), over: free)
        }
        for (pane, loss) in dropped where holders[pane]?.isHidden != false {
            free.size.height -= add(NativePaneNotice(title: loss.title, detail: nil, id: "native-dropped"), over: free)
        }
        for (pane, holder) in holders where !holder.isHidden {
            var frame = holder.frame.intersection(free)
            guard !frame.isNull else { continue }
            if let loss = dropped[pane] {
                frame.size.height -= add(NativePaneNotice(title: loss.title, detail: nil, id: "native-dropped"), over: frame)
            }
            (holder.cover as? PaneLoading)?.hasNotice = link == .up && late.keys.contains(pane)
            if link == .up, let reason = late[pane] {
                add(NativePaneNotice(title: "Reading the Pane…", detail: reason.map { "The last read failed: \($0)" },
                                     id: "native-screen-late"), over: frame)
            }
        }
    }

    /// Shows `notice` at the bottom of `frame`, and returns its height.
    @discardableResult
    private func add(_ notice: NativePaneNotice, over frame: CGRect) -> CGFloat {
        let view = NSHostingView(rootView: notice.environment(\.interfaceFontSize, fontSize()))
        view.identifier = NSUserInterfaceItemIdentifier(notice.id)
        view.sizingOptions = [.intrinsicContentSize]
        let size = view.fittingSize
        view.frame = CGRect(x: frame.midX - min(size.width, frame.width) / 2, y: max(frame.minY, frame.maxY - size.height),
                            width: min(size.width, frame.width), height: size.height)
        addSubview(view)
        notices.append(view)
        return size.height
    }

}

private extension CGSize {
    /// The frame, within a view of this size, of a Surface whose cells fill that view: `padding` lies outside it.
    func padded(by padding: CGPoint) -> CGRect {
        // Half a point more, so that rounding to pixels does not cost a column.
        CGRect(x: -padding.x, y: -padding.y, width: width + 2 * padding.x + 0.5, height: height + 2 * padding.y + 0.5)
    }
}

/// What shows in a Pane's place while its input or its link waits.
private struct NativePaneNotice: View {
    let title: String
    let detail: String?
    let id: String
    var retry: (() -> Void)?
    var repair: (String, () -> Void)?
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(fontSize.font(12, weight: .medium))
                    .lineLimit(id == "native-dropped" ? nil : 2)
                    .accessibilityIdentifier("\(id)-text")
                if let detail {
                    Text(detail)
                        .font(fontSize.font(11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            if let (title, fix) = repair { Button(title, action: fix) }
            if let retry { Button("Try now", action: retry) }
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
