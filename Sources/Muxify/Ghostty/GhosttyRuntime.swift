import AppKit
import Observation
import GhosttyKit
import MuxifyCore

/// Things libghostty asks the host app to do that only the app can decide.
protocol GhosttyRuntimeDelegate: AnyObject {
    func ghosttyOpenURL(_ url: URL)
    func ghosttyNewTab()
    func ghosttyNewWindow()
    func ghosttyNewSplit(_ direction: ghostty_action_split_direction_e)
    func ghosttyGotoSplit(_ direction: ghostty_action_goto_split_e)
    func ghosttyToggleSplitZoom()
    /// Ghostty's search, `start_search` on ⌘F, as Find in Pane, whose bar and keys are Muxify's own.
    func ghosttyStartSearch()
    func ghosttyEqualizeSplits()
    func ghosttyGotoTab(_ tab: Int32)
    func ghosttySurfaceClosed(_ view: TerminalSurfaceView)
    func ghosttyThemeChanged(_ theme: TerminalTheme)
    func ghosttyReloadConfig()
    func ghosttyPasteAttachments(from pasteboard: NSPasteboard, into view: TerminalSurfaceView) -> Bool
    /// The Terminal got a key or a mouse button from its user. It runs on every key, so it must stay as cheap as a
    /// Boolean read when there is nothing to do.
    func ghosttyTerminalInput()
}

extension GhosttyRuntimeDelegate {
    func ghosttyPasteAttachments(from pasteboard: NSPasteboard, into view: TerminalSurfaceView) -> Bool { false }
    func ghosttyTerminalInput() {}
}

/// The URL to open for a link clicked in the terminal.
enum TerminalLink {
    /// Ghostty sends a clicked path as the bare text it matched, such as `/tmp/a.png` or `~/notes.md`. As
    /// `URL(string:)` it has no scheme, and `NSWorkspace.open` fails on it with -50, so a path becomes a file URL.
    static func url(_ text: String) -> URL? {
        if text.hasPrefix("/") || text.hasPrefix("~/") || text == "~" {
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
        }
        return URL(string: text) ?? URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "")
    }
}

/// The colors of the active Ghostty theme, for tinting Muxify's own chrome.
struct TerminalTheme: Equatable {
    let background: NSColor
    let foreground: NSColor
    /// The theme's 16 ANSI colors, black to bright white, for accents that
    /// follow the Ghostty theme (the Command Palette's).
    let ansi: [NSColor]

    init(background: NSColor, foreground: NSColor, ansi: [NSColor] = []) {
        self.background = background
        self.foreground = foreground
        self.ansi = ansi
    }

    init?(config: ghostty_config_t) {
        guard let background = Self.color(config, "background"),
              let foreground = Self.color(config, "foreground") else { return nil }
        self.background = background
        self.foreground = foreground
        var palette = ghostty_config_palette_s()
        let key = "palette"
        let found = key.withCString { ghostty_config_get(config, &palette, $0, UInt(key.utf8.count)) }
        ansi = found ? withUnsafeBytes(of: palette.colors) { raw in
            raw.bindMemory(to: ghostty_config_color_s.self).prefix(16).map {
                NSColor(srgbRed: CGFloat($0.r) / 255, green: CGFloat($0.g) / 255, blue: CGFloat($0.b) / 255, alpha: 1)
            }
        } : []
    }

    /// The background and foreground in 8 bits per channel, as Ghostty's config holds them.
    var colours: TerminalColours? {
        func colour(_ color: NSColor) -> TerminalColour? {
            guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
            let channel = { (value: CGFloat) in UInt8((min(max(value, 0), 1) * 255).rounded()) }
            return TerminalColour(red: channel(rgb.redComponent), green: channel(rgb.greenComponent), blue: channel(rgb.blueComponent))
        }
        guard let background = colour(background), let foreground = colour(foreground) else { return nil }
        return TerminalColours(background: background, foreground: foreground)
    }

    var isDark: Bool {
        guard let rgb = background.usingColorSpace(.sRGB) else { return false }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent < 0.5
    }

    /// Header and sidebar: the terminal background shaded slightly toward the
    /// foreground, so they read as chrome around the terminal.
    var chrome: NSColor {
        background.blended(withFraction: 0.06, of: foreground) ?? background
    }

    var separator: NSColor {
        foreground.withAlphaComponent(isDark ? 0.18 : 0.14)
    }

    private static func color(_ config: ghostty_config_t, _ key: String) -> NSColor? {
        var color = ghostty_config_color_s()
        let found = key.withCString { ghostty_config_get(config, &color, $0, UInt(key.utf8.count)) }
        guard found else { return nil }
        return NSColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
    }
}

/// Owns the single `ghostty_app_t` and bridges libghostty's C callbacks. It is observable so that a view which reads
/// `fontSize`, such as the Git View's diff, draws again when Reload Config replaces `config`.
@Observable
final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    @ObservationIgnored private(set) var app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    private(set) var theme: TerminalTheme?
    @ObservationIgnored weak var delegate: GhosttyRuntimeDelegate?
    /// Where a Surface copies to and pastes from. A test gives its own, as every program of the Mac writes to the general one.
    @ObservationIgnored var clipboard = NSPasteboard.general

    private init() {}

    /// The terminal's `font-size` in points, so the Git View matches it.
    /// Ghostty's C API has no `font-family`.
    var fontSize: CGFloat? {
        guard let config else { return nil }
        var size: Float = 0
        let key = "font-size"
        guard key.withCString({ ghostty_config_get(config, &size, $0, UInt(key.utf8.count)) }), size > 0 else { return nil }
        return CGFloat(size)
    }

    /// Must run before any surface is created.
    func start(ghosttyConfigFile: String?, theme: String?, searchColors: String = "") {
        guard app == nil else { return }
        if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
            Diagnostics.report("ghostty_init failed")
            return
        }
        config = Self.loadConfig(ghosttyConfigFile: ghosttyConfigFile, theme: theme, searchColors: searchColors)

        var runtime = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: false,
            wakeup_cb: { _ in
                DispatchQueue.main.async { GhosttyRuntime.shared.tick() }
            },
            action_cb: { _, target, action in
                GhosttyRuntime.shared.handle(action: action, target: target)
            },
            read_clipboard_cb: { userdata, location, state in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state)
            },
            confirm_read_clipboard_cb: { userdata, string, state, request in
                GhosttyRuntime.confirmReadClipboard(userdata, string: string, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, content, count, _ in
                GhosttyRuntime.writeClipboard(userdata, location: location, content: content, count: count)
            },
            close_surface_cb: { userdata, _ in
                guard let view = TerminalSurfaceView.from(userdata) else { return }
                DispatchQueue.main.async { view.delegate?.ghosttySurfaceClosed(view) }
            }
        )
        app = ghostty_app_new(&runtime, config)
        if app == nil { Diagnostics.report("ghostty_app_new failed") }
        // Resolve a light:/dark: theme pair right away so the chrome has the
        // right colors before the first terminal exists. libghostty only
        // re-applies the config when the scheme *changes* (it starts as
        // light), so apply it once explicitly to get a CONFIG_CHANGE.
        setColorScheme(dark: NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        if let app, let config { ghostty_app_update_config(app, config) }

        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, true) }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, false) }
        }
        center.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main
        ) { _ in
            if let app = GhosttyRuntime.shared.app { ghostty_app_keyboard_changed(app) }
        }
    }

    /// For tests, after their last Surface: libghostty reads the process's environment again with each config, from
    /// where it lay at `start`, and crashes when a later test has changed it. The app changes it only before `start`.
    func stop() {
        guard let app else { return }
        self.app = nil
        ghostty_app_free(app)
        if let config { ghostty_config_free(config) }
        config = nil
        theme = nil
    }

    private var isTicking = false

    func tick() {
        guard let app else { return }
        isTicking = true
        defer { isTicking = false }
        ghostty_app_tick(app)
    }

    func setColorScheme(dark: Bool) {
        guard let app else { return }
        ghostty_app_set_color_scheme(app, dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    /// Grows with each config that libghostty gets, for what depends on a setting that its C API does not give.
    private(set) var configGeneration = 0

    /// Re-reads the config files. libghostty answers with CONFIG_CHANGE,
    /// which carries the resolved theme colors.
    func reloadConfig(ghosttyConfigFile: String?, theme: String?, searchColors: String) {
        guard let app,
              let fresh = Self.loadConfig(ghosttyConfigFile: ghosttyConfigFile, theme: theme, searchColors: searchColors) else { return }
        ghostty_app_update_config(app, fresh)
        configGeneration += 1
        // Free the old config only after libghostty has switched to the new one.
        if let old = config { ghostty_config_free(old) }
        config = fresh
    }

    /// Re-applies the current config, e.g. after the light/dark appearance
    /// changed and a theme pair needs to resolve to the other theme.
    private func softReload(target: ghostty_target_s) {
        guard let app, let config else { return }
        if target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface {
            ghostty_surface_update_config(surface, config)
        } else {
            ghostty_app_update_config(app, config)
        }
        configGeneration += 1
    }

    /// Only from CONFIG_CHANGE: a freshly loaded config has the built-in
    /// default colors until libghostty applies the light/dark state to it.
    private func updateTheme(from config: ghostty_config_t) {
        guard let theme = TerminalTheme(config: config), theme != self.theme else { return }
        self.theme = theme
        delegate?.ghosttyThemeChanged(theme)
    }

    /// The user's normal Ghostty config (~/.config/ghostty/config etc.), so
    /// fonts, themes and keybinds match their standalone Ghostty, with the
    /// file the Config names on top, as `ghostty --config-file=` does. The
    /// Config's `ghostty.theme` goes over them all; without it, Muxify's
    /// default theme goes under them, so a theme from a Ghostty config wins.
    /// `searchColors`, the settings of `ui.find_colors`, go over them too.
    private static func loadConfig(ghosttyConfigFile: String?, theme: String?, searchColors: String) -> ghostty_config_t? {
        guard let config = ghostty_config_new() else { return nil }
        if theme == nil { load("theme = \(Config.defaultGhosttyTheme)", into: config) }
        ghostty_config_load_default_files(config)
        if let ghosttyConfigFile { ghostty_config_load_file(config, ghosttyConfigFile) }
        ghostty_config_load_recursive_files(config)
        load([theme.map { "theme = \($0)" }, searchColors].compactMap { $0 }.joined(separator: "\n"), into: config)
        ghostty_config_finalize(config)
        for i in 0..<ghostty_config_diagnostics_count(config) {
            let diagnostic = ghostty_config_get_diagnostic(config, i)
            if let message = diagnostic.message { Diagnostics.report("ghostty config: \(String(cString: message))") }
        }
        return config
    }

    /// Loads a Ghostty config file that has only `settings`, as libghostty reads settings only from files.
    private static func load(_ settings: String, into config: ghostty_config_t) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-\(getpid())-settings.ghostty")
        do {
            try "\(settings)\n".write(to: file, atomically: true, encoding: .utf8)
        } catch {
            Diagnostics.report("ghostty settings: \(error.localizedDescription)")
            return
        }
        ghostty_config_load_file(config, file.path)
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: - Actions

    /// libghostty calls this while it holds the surface, such as inside `ghostty_surface_key`. Freeing that surface
    /// (`TerminalSurfaceView.close`) inside the call waits for it forever, and so does a nested loop that frees one,
    /// such as `NSApp.terminate`'s. So each action that reaches the App Windows and their Environments runs after it.
    private func handle(action: ghostty_action_s, target: ghostty_target_s) -> Bool {
        let surfaceView: TerminalSurfaceView? = target.tag == GHOSTTY_TARGET_SURFACE
            ? TerminalSurfaceView.from(ghostty_surface_userdata(target.target.surface))
            : nil
        // A retired/orphaned surface must never fall back to a different
        // window's Environment. Only app-targeted actions use focused routing.
        let actionDelegate = target.tag == GHOSTTY_TARGET_SURFACE ? surfaceView?.delegate : delegate
        // A run loop block, not a main queue block: a nested loop inside a main queue block runs no other main queue
        // block, and quitting waits for one (`AppDelegate.requestTermination`).
        func later(_ work: @escaping () -> Void) { RunLoop.main.perform(inModes: [.common], block: work) }

        switch action.tag {
        case GHOSTTY_ACTION_QUIT:
            later { NSApp.terminate(nil) }
        case GHOSTTY_ACTION_OPEN_URL:
            let raw = action.action.open_url
            guard let ptr = raw.url else { return false }
            let data = Data(bytes: ptr, count: Int(raw.len))
            guard let url = TerminalLink.url(String(decoding: data, as: UTF8.self)) else { return false }
            later { actionDelegate?.ghosttyOpenURL(url) }
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            surfaceView?.setCursorShape(action.action.mouse_shape)
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            NSCursor.setHiddenUntilMouseMoves(action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN)
        case GHOSTTY_ACTION_NEW_TAB:
            later { actionDelegate?.ghosttyNewTab() }
        case GHOSTTY_ACTION_NEW_WINDOW:
            later { actionDelegate?.ghosttyNewWindow() }
        case GHOSTTY_ACTION_NEW_SPLIT:
            let direction = action.action.new_split
            later { actionDelegate?.ghosttyNewSplit(direction) }
        case GHOSTTY_ACTION_GOTO_SPLIT:
            let direction = action.action.goto_split
            later { actionDelegate?.ghosttyGotoSplit(direction) }
        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            later { actionDelegate?.ghosttyToggleSplitZoom() }
        case GHOSTTY_ACTION_START_SEARCH:
            later { actionDelegate?.ghosttyStartSearch() }
        case GHOSTTY_ACTION_SEARCH_TOTAL:
            let total = Int(action.action.search_total.total)
            later { surfaceView?.searched(.total(total < 0 ? nil : total)) }
        case GHOSTTY_ACTION_SEARCH_SELECTED:
            let selected = Int(action.action.search_selected.selected)
            later { surfaceView?.searched(.selected(selected < 0 ? nil : selected)) }
        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
            later { actionDelegate?.ghosttyEqualizeSplits() }
        case GHOSTTY_ACTION_GOTO_TAB:
            let tab = action.action.goto_tab.rawValue
            later { actionDelegate?.ghosttyGotoTab(tab) }
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // tmux client exited (detach, server gone): skip libghostty's
            // "press any key" screen and let the app show its own placeholder.
            guard let surfaceView else { return false }
            later { surfaceView.delegate?.ghosttySurfaceClosed(surfaceView) }
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            if action.action.reload_config.soft {
                softReload(target: target)
            } else {
                later { actionDelegate?.ghosttyReloadConfig() }
            }
        case GHOSTTY_ACTION_RING_BELL:
            // tmux rings the bell for activity in other Windows (monitor-activity),
            // which is constant with agents running, so never beep. Like
            // Ghostty's default, only ask for attention while in the background.
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        case GHOSTTY_ACTION_CONFIG_CHANGE:
            // Only valid during this callback, so read the colors right away.
            if let changed = action.action.config_change.config { updateTheme(from: changed) }
        case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_PWD, GHOSTTY_ACTION_CELL_SIZE,
             GHOSTTY_ACTION_COLOR_CHANGE, GHOSTTY_ACTION_MOUSE_OVER_LINK,
             GHOSTTY_ACTION_RENDERER_HEALTH, GHOSTTY_ACTION_SCROLLBAR, GHOSTTY_ACTION_END_SEARCH:
            // Sidebar labels come from tmux; nothing to do for these in the POC.
            return true
        default:
            return false
        }
        return true
    }

    // MARK: - Clipboard

    private static func readClipboard(_ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e, state: UnsafeMutableRawPointer?) -> Bool {
        guard let view = TerminalSurfaceView.from(userdata), let surface = view.surface else { return false }
        // Key-bound Paste enters here synchronously. A remote OSC 52 read
        // must never initiate an attachment upload.
        if view.isHandlingKeyDown, view.pasteAttachments(from: shared.clipboard) {
            ghostty_surface_complete_clipboard_request(surface, "", state, false)
            return true
        }
        let string = shared.clipboard.string(forType: .string) ?? ""
        string.withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, false) }
        return true
    }

    private static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        string: UnsafePointer<CChar>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let surface = TerminalSurfaceView.from(userdata)?.surface else { return }
        // Pastes the user initiated are confirmed; programs reading the
        // clipboard through OSC 52 get nothing.
        let allowed = request == GHOSTTY_CLIPBOARD_REQUEST_PASTE
        let value = allowed ? (string.map { String(cString: $0) } ?? "") : ""
        value.withCString { ghostty_surface_complete_clipboard_request(surface, $0, state, true) }
    }

    private static func writeClipboard(_ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e,
                                       content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int) {
        // A program's write comes from the terminal's thread, through the tick. The user's copy comes from their event.
        if shared.isTicking, let view = TerminalSurfaceView.from(userdata), !view.programsMayCopy() { return }
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let content, count > 0 else { return }
        var text: String?
        for i in 0..<count {
            let item = content[i]
            guard let data = item.data else { continue }
            let mime = item.mime.map { String(cString: $0) } ?? "text/plain"
            if mime.hasPrefix("text/plain") || text == nil {
                text = String(cString: data)
            }
        }
        guard let text else { return }
        DispatchQueue.main.async {
            shared.clipboard.clearContents()
            shared.clipboard.setString(text, forType: .string)
        }
    }
}
