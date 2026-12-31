import AppKit
import GhosttyKit
import MuxifyCore

/// Where a Surface's output comes from, and where its input goes.
enum SurfaceIO {
    /// Ghostty runs the command on a PTY. Nil starts it in the home folder.
    case program(command: String, workingDirectory: String?)
    /// The app gives the output with `write`. `onInput` gets, on the main thread, what the Surface would write to a
    /// program: keys, mouse reports, pastes, focus reports and the answers to a program's queries.
    case app(onInput: (Data) -> Void)
}

/// An NSView that hosts one libghostty surface. libghostty attaches its own
/// Metal layer to this view and runs the PTY, if the Surface has a program; we
/// forward input, size, scale and focus. Input handling follows Ghostty's own
/// macOS SurfaceView.
final class TerminalSurfaceView: NSView {
    private(set) var surface: ghostty_surface_t?
    weak var delegate: GhosttyRuntimeDelegate?

    /// Set on the Surface of a tmux Pane: a typed key then goes here by name, and Ghostty encodes none, since tmux
    /// reads the key tables.
    var typed: ((PaneInput) -> Void)?
    /// Whether a program that this Surface shows may write the clipboard (OSC 52).
    var programsMayCopy: () -> Bool = { true }
    /// A key binding of Ghostty ran on a Surface with `typed`.
    var ranBinding: ((NSEvent) -> Void)?
    /// The user gave this Surface a key or a mouse button.
    var userActed: ((NSEvent) -> Void)?

    private var markedText = NSMutableAttributedString()
    /// Non-nil while inside keyDown: collects text produced by interpretKeyEvents.
    private var keyTextAccumulator: [String]?
    /// Timestamp of a key equivalent we passed on, to detect AppKit re-sending it.
    private var lastPerformKeyEvent: TimeInterval?
    private var cursor: NSCursor = .iBeam
    private var trackingArea: NSTrackingArea?
    /// The window's screen and occlusion changes, while the view is in a window.
    private var windowObservers: [NSObjectProtocol] = []
    /// Screen reconfigurations and screen wakes, for as long as the surface lives.
    private var displayObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// The occlusion last sent to libghostty; nil before the first.
    private var isWindowVisible: Bool?
    /// Coalesces the bursts of screen-parameter changes a wake brings into one display sync.
    private var displaySync: Scheduled?
    private let scheduler: any Scheduler
    private(set) var isHandlingKeyDown = false
    /// The bytes of an `.app` Surface; nil for a program's.
    private let bytes: SurfaceBytes?

    static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalSurfaceView? {
        guard let userdata else { return nil }
        return Unmanaged<TerminalSurfaceView>.fromOpaque(userdata).takeUnretainedValue()
    }

    /// `recorder` gets the bytes that an `.app` Surface gives to Ghostty.
    init?(io: SurfaceIO, delegate: GhosttyRuntimeDelegate, scheduler: any Scheduler = SystemScheduler.shared,
          recorder: PaneRecorder? = nil) {
        self.scheduler = scheduler
        bytes = if case .app(let onInput) = io { SurfaceBytes(recorder: recorder, onInput: onInput) } else { nil }
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        self.delegate = delegate
        guard let app = GhosttyRuntime.shared.app else { return nil }

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(
            macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque())
        )
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        config.context = GHOSTTY_SURFACE_CONTEXT_WINDOW

        switch io {
        case .program(let command, let workingDirectory):
            surface = Self.programSurface(app, config, running: command, in: workingDirectory)
        case .app:
            surface = bytes?.makeSurface(app, config)
        }
        guard surface != nil else { return nil }
        observeDisplays()
        updateColorScheme()
        registerForDraggedTypes(GhosttyInput.dropTypes)
    }

    private static func programSurface(_ app: ghostty_app_t, _ config: ghostty_surface_config_s, running command: String,
                                       in workingDirectory: String?) -> ghostty_surface_t? {
        var config = config
        // libghostty otherwise appends Contents/MacOS and points GHOSTTY_BIN_DIR
        // there. That folder holds only the app, so the tmux client, and a
        // server it starts, would not have the bundled CLI.
        let environment = [("MUXIFY_TERMINAL", "1")] + ["PATH", "GHOSTTY_BIN_DIR"].compactMap { key -> (String, String)? in
            ProcessInfo.processInfo.environment[key].map { (key, $0) }
        }
        let strings = environment.flatMap { [strdup($0.0), strdup($0.1)] }
        defer { strings.forEach { free($0) } }
        var variables = environment.indices.map {
            ghostty_env_var_s(key: UnsafePointer(strings[$0 * 2]), value: UnsafePointer(strings[$0 * 2 + 1]))
        }
        let cwd = workingDirectory ?? NSHomeDirectory()
        return command.withCString { commandPtr in
            cwd.withCString { cwdPtr in
                config.command = commandPtr
                config.working_directory = cwdPtr
                return variables.withUnsafeMutableBufferPointer { buffer in
                    config.env_vars = buffer.baseAddress
                    config.env_var_count = buffer.count
                    return ghostty_surface_new(app, &config)
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    deinit {
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        displayObservers.forEach { $0.center.removeObserver($0.token) }
        displaySync?.cancel()
        guard let surface else { return }
        bytes?.close()
        ghostty_surface_free(surface)
    }

    /// Gives an `.app` Surface output to show, after all that it got before. For the main thread, and only for `.app`:
    /// a program's Surface takes none. It returns before the Surface has read the bytes, unless much waits to be read.
    /// After `close()` it does nothing.
    func write(_ output: Data) {
        bytes?.write(output)
    }

    /// Gives an `.app` Surface a whole screen, which starts with a full reset. The terminal reads it, and all that
    /// comes after it, when it has the view's size: it takes a new one later than the view does.
    func write(screen: Data, drawn: @escaping () -> Void = {}) {
        bytes?.write(screen, sized: true) { [weak self] in
            guard let self, let surface else { return }
            onNewScreen?()
            ghostty_surface_refresh(surface)
            // A hidden window has no display link. Request a synchronous Metal presentation there too.
            DispatchQueue.main.async { [weak self] in
                guard let surface = self?.surface else { return }
                ghostty_surface_draw(surface)
                drawn()
            }
        }
    }

    /// The text of the screen, wherever the user scrolled, once an `.app` Surface has read all that it got before.
    func readScreen(_ answer: @escaping @MainActor (String) -> Void) {
        bytes?.afterOutput { [weak self] in
            guard let surface = self?.surface else { return }
            func corner(_ coord: ghostty_point_coord_e) -> ghostty_point_s {
                ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: coord, x: 0, y: 0)
            }
            let all = ghostty_selection_s(top_left: corner(GHOSTTY_POINT_COORD_TOP_LEFT),
                                          bottom_right: corner(GHOSTTY_POINT_COORD_BOTTOM_RIGHT), rectangle: false)
            var text = ghostty_text_s()
            // Ghostty gives no text for an empty screen.
            guard ghostty_surface_read_text(surface, all, &text) else { return answer("") }
            defer { ghostty_surface_free_text(surface, &text) }
            answer(text.text.map {
                String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(text.text_len)), as: UTF8.self)
            } ?? "")
        }
    }

    /// Frees the libghostty surface (kills the PTY child if still running).
    func close() {
        guard let surface else { return }
        self.surface = nil
        displaySync?.cancel()
        bytes?.close()
        ghostty_surface_free(surface)
    }

    var processExited: Bool {
        guard let surface else { return true }
        return ghostty_surface_process_exited(surface)
    }

    private struct GridKey: Equatable {
        let screen, cell, cells: SIMD2<Int>
        let scale: CGFloat
        let config: Int
    }

    private var lastGrid: (key: GridKey, grid: TerminalGrid)?

    /// Read on each move of the pointer. The text read waits for the lock that Ghostty holds while it draws output, so
    /// it runs again only when the size, the font or the config changed.
    var grid: TerminalGrid? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        let key = GridKey(screen: [Int(size.width_px), Int(size.height_px)], cell: [Int(size.cell_width_px), Int(size.cell_height_px)],
                          cells: [Int(size.columns), Int(size.rows)], scale: convertToBacking(NSSize(width: 1, height: 1)).width,
                          config: GhosttyRuntime.shared.configGeneration)
        if let lastGrid, lastGrid.key == key { return lastGrid.grid }
        let first = ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: 0)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: first, bottom_right: first, rectangle: false), &text)
        else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        var x = 0.0, imeBottom = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &imeBottom, &width, &height)
        let grid = TerminalGrid(columns: key.cells.x, rows: key.cells.y, cellPixels: (key.cell.x, key.cell.y),
                                screenPixels: (key.screen.x, key.screen.y),
                                firstText: CGPoint(x: text.tl_px_x, y: text.tl_px_y), imeBottom: imeBottom, scale: key.scale)
        lastGrid = grid.map { (key, $0) }
        return grid
    }

    /// Path of the PTY slave, e.g. `/dev/ttys012`. Identifies our tmux client.
    var ttyName: String? {
        guard let surface else { return nil }
        let value = ghostty_surface_tty_name(surface)
        defer { ghostty_string_free(value) }
        guard let ptr = value.ptr, value.len > 0 else { return nil }
        let name = String(decoding: Data(bytes: ptr, count: Int(value.len)), as: UTF8.self)
        return name.isEmpty ? nil : name
    }

    func setVisible(_ visible: Bool) {
        guard let surface else { return }
        ghostty_surface_set_occlusion(surface, visible)
    }

    func performBinding(_ action: String) {
        if action == "paste_from_clipboard", pasteAttachments(from: .general) { return }
        guard let surface else { return }
        _ = action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }

    // MARK: - Search

    enum SearchReport: Equatable {
        case total(Int?), selected(Int?)
    }

    /// Gets what Ghostty's search in this Surface found. A search runs on, and reports again as output comes.
    var onSearch: ((SearchReport) -> Void)?
    /// A screen from `write(screen:)` replaced all lines, and with them the search's current match, which Ghostty does
    /// not report.
    var onNewScreen: (() -> Void)?
    func searched(_ report: SearchReport) { onSearch?(report) }

    // MARK: - Geometry

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Ghostty starts focused. A Pane that has never been first responder gets no resignation to correct it.
        if bytes != nil, let surface {
            ghostty_surface_set_focus(surface, window?.firstResponder === self)
        }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        guard let window else { return }
        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateDisplayID()
            },
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                self?.syncOcclusion()
            },
        ]
        updateContentScale()
        updateDisplayID()
        updateSurfaceSize()
        syncOcclusion()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentScale()
        updateSurfaceSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColorScheme()
    }

    private func updateSurfaceSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let size = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(size.width.rounded(.down)), UInt32(size.height.rounded(.down)))
        let grid = ghostty_surface_size(surface)
        bytes?.resized(rows: Int(grid.rows), columns: Int(grid.columns))
    }

    private func updateContentScale() {
        guard let surface, let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        let backing = convertToBacking(NSRect(x: 0, y: 0, width: 100, height: 100))
        ghostty_surface_set_content_scale(surface, backing.width / 100, backing.height / 100)
    }

    private func updateDisplayID() {
        guard let surface,
              let number = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return }
        ghostty_surface_set_display_id(surface, number.uint32Value)
    }

    /// Tells libghostty when the window is hidden or shown, as Ghostty's own app does. The renderer stops its display
    /// link while hidden and, when shown again, restarts it and rebuilds the frame. Screens going to sleep hide the
    /// window, so a wake restarts the renderer instead of leaving it on a stale frame.
    private func syncOcclusion() {
        guard let surface, let window else { return }
        let visible = window.occlusionState.contains(.visible)
        guard visible != isWindowVisible else { return }
        isWindowVisible = visible
        ghostty_surface_set_occlusion(surface, visible)
        if visible { syncDisplay(reason: nil) }
    }

    /// Screen reconfigurations do not move the window to another screen, so `didChangeScreenNotification` misses
    /// them. A surface made while the Mac had no display, in a dark wake, has no display link until it is given a
    /// display again.
    private func observeDisplays() {
        let app = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        displayObservers = [
            (app, app.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleDisplaySync(reason: "screen parameters changed")
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleDisplaySync(reason: "screens woke")
            }),
        ]
    }

    /// A wake brings a burst of screen-parameter changes; sync once, after the burst settles.
    private func scheduleDisplaySync(reason: String) {
        displaySync?.cancel()
        displaySync = scheduler.after(.milliseconds(500)) { [weak self] in self?.syncDisplay(reason: reason) }
    }

    /// Gives libghostty the window's display again, which creates a display link that is missing, and asks it to
    /// draw the frame afresh. A `reason` goes to the Diagnostics log.
    private func syncDisplay(reason: String?) {
        displaySync = nil
        guard let surface, window != nil else { return }
        updateDisplayID()
        ghostty_surface_refresh(surface)
        guard let reason else { return }
        let screen = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        Diagnostics.report("terminal display synced after \(reason): display \(screen.map { "\($0)" } ?? "none")")
    }

    private func updateColorScheme() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        GhosttyRuntime.shared.setColorScheme(dark: dark)
        if let surface {
            ghostty_surface_set_color_scheme(surface, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
        }
    }

    // MARK: - Focus

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let surface { ghostty_surface_set_focus(surface, true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result, let surface { ghostty_surface_set_focus(surface, false) }
        return result
    }

    // MARK: - Cursor

    func setCursorShape(_ shape: ghostty_action_mouse_shape_e) {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: cursor = .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT: cursor = .iBeam
        case GHOSTTY_MOUSE_SHAPE_POINTER: cursor = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_GRAB: cursor = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: cursor = .closedHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: cursor = .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP: cursor = .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE,
             GHOSTTY_MOUSE_SHAPE_E_RESIZE, GHOSTTY_MOUSE_SHAPE_W_RESIZE: cursor = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE,
             GHOSTTY_MOUSE_SHAPE_N_RESIZE, GHOSTTY_MOUSE_SHAPE_S_RESIZE: cursor = .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: cursor = .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: cursor = .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_COPY: cursor = .dragCopy
        case GHOSTTY_MOUSE_SHAPE_ALIAS: cursor = .dragLink
        default: cursor = .arrow
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        delegate?.ghosttyTerminalInput()
        window?.makeFirstResponder(self)
        sendMouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
        userActed?(event)
    }

    override func mouseUp(with event: NSEvent) {
        sendMouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT)
        userActed?(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        delegate?.ghosttyTerminalInput()
        sendMouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT)
        userActed?(event)
    }

    override func rightMouseUp(with event: NSEvent) {
        sendMouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT)
        userActed?(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        delegate?.ghosttyTerminalInput()
        sendMouseButton(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        sendMouseButton(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE)
    }

    override func mouseMoved(with event: NSEvent) { sendMousePosition(event) }
    override func mouseDragged(with event: NSEvent) { sendMousePosition(event) }
    override func rightMouseDragged(with event: NSEvent) { sendMousePosition(event) }
    override func otherMouseDragged(with event: NSEvent) { sendMousePosition(event) }
    override func mouseEntered(with event: NSEvent) { sendMousePosition(event) }

    override func mouseExited(with event: NSEvent) {
        guard let surface else { return }
        // Negative coordinates tell libghostty the pointer left (clears link hover).
        ghostty_surface_mouse_pos(surface, -1, -1, GhosttyInput.mods(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        var x = event.scrollingDeltaX
        var y = event.scrollingDeltaY
        let precise = event.hasPreciseScrollingDeltas
        if precise {
            // Same multiplier Ghostty uses so trackpad scrolling feels native.
            x *= 2
            y *= 2
        }
        ghostty_surface_mouse_scroll(surface, x, y, GhosttyInput.scrollMods(precise: precise, phase: event.momentumPhase))
    }

    private func sendMouseButton(_ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        sendMousePosition(event)
        _ = ghostty_surface_mouse_button(surface, state, button, GhosttyInput.mods(event.modifierFlags))
    }

    private func sendMousePosition(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, GhosttyInput.mods(event.modifierFlags))
    }

    // MARK: - Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, let surface, window?.firstResponder === self else { return false }

        // Ghostty keybinds (including the user's cmd+… → tmux bindings) win
        // over menu shortcuts while the terminal is focused.
        if isBinding(event) {
            keyDown(with: event)
            return true
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            // Pass ctrl+return through instead of letting AppKit treat it as a menu equivalent.
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            // ctrl+/ should behave like ctrl+_ as in other terminals.
            guard event.modifierFlags.contains(.control),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"
        default:
            // AppKit sometimes synthesizes zero-timestamp events (e.g. cmd+. -> escape).
            if event.timestamp == 0 { return false }
            guard event.modifierFlags.contains(.command) else {
                lastPerformKeyEvent = nil
                return false
            }
            // AppKit calls performKeyEquivalent twice for an unhandled
            // equivalent; the second time we deliver it to the terminal.
            if let last = lastPerformKeyEvent, last == event.timestamp {
                lastPerformKeyEvent = nil
                equivalent = event.characters ?? ""
                break
            }
            lastPerformKeyEvent = event.timestamp
            return false
        }

        guard let synthesized = NSEvent.keyEvent(
            with: .keyDown,
            location: event.locationInWindow,
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: equivalent,
            charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) else { return false }
        keyDown(with: synthesized)
        return true
    }

    private func isBinding(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        var keyEvent = GhosttyInput.keyEvent(event, action: GHOSTTY_ACTION_PRESS)
        return (event.characters ?? "").withCString { ptr -> Bool in
            keyEvent.text = ptr
            var flags = ghostty_binding_flags_e(0)
            return ghostty_surface_key_is_binding(surface, keyEvent, &flags)
        }
    }

    override func keyDown(with event: NSEvent) {
        defer { userActed?(event) }
        delegate?.ghosttyTerminalInput()
        isHandlingKeyDown = true
        defer { isHandlingKeyDown = false }
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        // Respect macos-option-as-alt: libghostty tells us which modifiers
        // should participate in text translation.
        let translationGhosttyMods = ghostty_surface_key_translation_mods(surface, GhosttyInput.mods(event.modifierFlags))
        var translationMods = event.modifierFlags
        for (flag, mod) in GhosttyInput.modifierPairs {
            if translationGhosttyMods.rawValue & mod.rawValue != 0 {
                translationMods.insert(flag)
            } else {
                translationMods.remove(flag)
            }
        }
        let translationEvent: NSEvent
        if translationMods == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent = NSEvent.keyEvent(
                with: event.type,
                location: event.locationInWindow,
                modifierFlags: translationMods,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            ) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let hadMarkedText = markedText.length > 0

        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        interpretKeyEvents([translationEvent])
        syncPreedit(clearIfNeeded: hadMarkedText)

        if let typed {
            if !isBinding(event) {
                // While a dead key or an input method composes, its keys are not the program's.
                guard markedText.length == 0 else { return }
                let texts = keyTextAccumulator ?? []
                if hadMarkedText {
                    if !texts.isEmpty { typed(.text(texts.joined())) }
                } else if let input = GhosttyInput.paneInput(event, translation: translationEvent, text: texts.joined()) {
                    typed(input)
                }
                return
            }
            defer { ranBinding?(event) }
        }

        if let texts = keyTextAccumulator, !texts.isEmpty {
            for text in texts {
                sendKey(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            sendKey(
                action,
                event: event,
                translationEvent: translationEvent,
                text: GhosttyInput.characters(translationEvent),
                composing: markedText.length > 0 || hadMarkedText
            )
        }
    }

    override func keyUp(with event: NSEvent) {
        guard typed == nil else { return }
        sendKey(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard typed == nil, let mod = GhosttyInput.modifier(forKeyCode: event.keyCode), !hasMarkedText() else { return }
        var action = GHOSTTY_ACTION_RELEASE
        if GhosttyInput.mods(event.modifierFlags).rawValue & mod.rawValue != 0,
           GhosttyInput.sidePressed(keyCode: event.keyCode, flags: event.modifierFlags) {
            action = GHOSTTY_ACTION_PRESS
        }
        sendKey(action, event: event)
    }

    private func sendKey(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) {
        guard let surface else { return }
        var keyEvent = GhosttyInput.keyEvent(event, action: action, translationMods: translationEvent?.modifierFlags)
        keyEvent.composing = composing
        // Control characters are encoded by libghostty from the keycode, not sent as text.
        if let text, let first = text.utf8.first, first >= 0x20 {
            _ = text.withCString { ptr in
                keyEvent.text = ptr
                return ghostty_surface_key(surface, keyEvent)
            }
        } else {
            _ = ghostty_surface_key(surface, keyEvent)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { ghostty_surface_preedit(surface, $0, UInt(string.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: - Drag and drop

    /// Where promised drops (screenshot thumbnails) are copied so programs in
    /// tmux can read them.
    private static let dropStagingDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("muxify-drops", isDirectory: true)

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let types = sender.draggingPasteboard.types,
              !Set(types).isDisjoint(with: GhosttyInput.dropTypes) else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        drop(from: sender.draggingPasteboard)
    }

    /// What a drop of `pasteboard` on this Surface does.
    func drop(from pasteboard: NSPasteboard) -> Bool {
        if pasteAttachments(from: pasteboard) { return true }
        guard let surface,
              let text = GhosttyInput.dropText(pasteboard, stagingDirectory: Self.dropStagingDirectory)
        else { return false }
        // Sent as a paste (bracketed when the program asks for it), like Ghostty.
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
        return true
    }

    // MARK: - Edit menu

    func pasteAttachments(from pasteboard: NSPasteboard) -> Bool {
        guard surface != nil else { return false }
        return delegate?.ghosttyPasteAttachments(from: pasteboard, into: self) ?? false
    }

    @objc func copy(_ sender: Any?) { performBinding("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { performBinding("paste_from_clipboard") }
    @objc override func selectAll(_ sender: Any?) { performBinding("select_all") }
}

// MARK: - NSTextInputClient (IME, dead keys, emoji picker)

extension TerminalSurfaceView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        switch string {
        case let value as NSAttributedString: text = value.string
        case let value as String: text = value
        default: return
        }
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(text)
            return
        }
        // Text not produced by a key press (e.g. the emoji picker).
        guard let surface else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    override func doCommand(by selector: Selector) {
        // A cmd+key we let AppKit try as a menu equivalent came back as a
        // command: re-send it so it reaches keyDown and gets encoded.
        if let last = lastPerformKeyEvent, let current = NSApp.currentEvent, last == current.timestamp {
            NSApp.sendEvent(current)
            return
        }
        // Keys like arrows or return arrive here; libghostty encodes them from
        // the key event, so there is nothing to do (and no beep).
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let value as NSAttributedString: markedText = NSMutableAttributedString(attributedString: value)
        case let value as String: markedText = NSMutableAttributedString(string: value)
        default: return
        }
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }

    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let viewRect = NSRect(x: x, y: bounds.height - y, width: width, height: max(height, 1))
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }
}
