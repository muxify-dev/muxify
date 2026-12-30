#if DEBUG
import AppKit
import MuxifyCore
import os

/// Lets scripts/verify drive a Debug build through its accessibility tree.
/// The script writes `command.json` (with a fresh nonce) into the folder
/// named by MUXIFY_TEST_DRIVER; a timer on the main run loop answers each new
/// nonce in `result.json`, and names the nonce in `taken` as it starts it. A `dump` with `hold` waits in the app until
/// the dump changes (`Changed`). Commands: dump, press, set, focus, action, drag, hover, snapshot, responder, copy_selection, scroll, stall,
/// system_error, git_delay, binding, keybind, counts, links, menus, menu, each with the option `reveal` that scrolls the target into view first, and `watch` that reads
/// frames of elements in each drawn frame after it. None of
/// them activates the app, opens a menu or moves the pointer, so a run never takes focus.
enum TestDriver {
    private static var activity: NSObjectProtocol?
    private static var timer: Timer?
    private static var lastNonce: String?
    /// True when a verify run drives this process.
    private(set) static var isRunning = false
    /// How long the Local link holds a Git View read back before it runs, by the read's case name, as `git_delay` set
    /// it: a slow read, for a check that the Git View shows the other parts without it.
    private(set) static var gitDelays: [String: TimeInterval] = [:]
    /// The `muxify://` links that the app has handled, latest last, for `links`. LaunchServices hands a link to the app
    /// some time after `open` returns, so a check that sent one knows only from this list that the app took it.
    private static var links: [String] = []
    /// MUXIFY_VERIFY_TIME_SCALE, which the harness also scales its own deadlines by: the driver's own waits for a busy
    /// app, as a drag's wait for its destination, last this many times longer. Unset or below 1 means 1.
    private static let timeScale: Double = {
        let value = ProcessInfo.processInfo.environment["MUXIFY_VERIFY_TIME_SCALE"]?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let scale = Double(value), scale.isFinite, scale >= 1 else { return 1 }
        return scale
    }()

    /// Call after the app handled a `muxify://` link.
    static func handled(_ url: URL) {
        guard isRunning else { return }
        links = (links + [url.absoluteString]).suffix(100)
    }

    /// Call before anything else at launch: it must see TMUX before
    /// AppEnvironment clears it, and must refuse before the first tmux call.
    static func startIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let folderPath = environment["MUXIFY_TEST_DRIVER"] else { return }
        let folder = URL(fileURLWithPath: folderPath)
        if let reason = sandboxViolation(folder: folder, environment: environment) {
            FileHandle.standardError.write(Data("muxify test driver: refusing to start: \(reason)\n".utf8))
            exit(1)
        }
        isRunning = true
        wakeAccessibility()

        // A verify run keeps the app in the background; without this, App Nap
        // throttles the timer and every command waits seconds.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Muxify test driver")

        let timer = Timer(timeInterval: 0.02, repeats: true) { _ in poll(folder) }
        // Context menus and sheets run the main loop in their own modes.
        for mode in [RunLoop.Mode.common, .eventTracking, .modalPanel] {
            RunLoop.main.add(timer, forMode: mode)
        }
        self.timer = timer
        startVirtualPointer(environment)
        keepPressedWindowsInPlace()
        watchStalls(folder)
        try? "ready \(getpid())".write(to: folder.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
    }

    /// The event number of each mouse event the driver makes, so the virtual pointer lets the queued ones through.
    fileprivate static let ownEventNumber = 0x4D58
    private static var pointerMonitor: Any?
    /// How many mouse events from the window server the virtual pointer dropped, for `counts`.
    private static var droppedPointerEvents = 0

    /// The checks move a pointer of their own (`hover`, `click`, `drag`) and never the real one. The real pointer still
    /// sends events: the user's mouse, and windows of other sandbox apps that open and close under it. One real exit
    /// ends a hover that the driver made. So each mouse event that the driver did not make is dropped before AppKit
    /// sees it. MUXIFY_VERIFY_REAL_POINTER=1 keeps the real pointer, for a check by hand.
    private static func startVirtualPointer(_ environment: [String: String]) {
        guard environment["MUXIFY_VERIFY_REAL_POINTER"] != "1" else {
            return NSLog("muxify test driver: the real pointer reaches the app")
        }
        let own: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved]
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel, .magnify, .swipe, .rotate, .smartMagnify, .pressure,
        ]) { event in
            // eventNumber is valid only on a mouse event; the driver queues only these.
            if own.contains(event.type), event.eventNumber == ownEventNumber {
                // A queued press goes to AppKit right after this returns, before the main queue runs again.
                if event.type == .leftMouseDown {
                    pressedWindow = event.window
                    DispatchQueue.main.async { pressedWindow = nil }
                }
                return event
            }
            droppedPointerEvents += 1
            return nil
        }
        keepWindowsFromTheRealPointer()
        NSLog("muxify test driver: virtual pointer on, the real pointer's events are dropped")
    }

    /// `performDrag` hands the window to the window server, which moves it with the real pointer and sends the app no
    /// event that the virtual pointer could drop. A mouse the user moves around a made press can then move the App
    /// Window. So a made press starts no such drag.
    private static func keepWindowsFromTheRealPointer() {
        let selector = #selector(NSWindow.performDrag(with:))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Drag = @convention(c) (NSWindow, Selector, NSEvent) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Drag.self)
        let drag: @convention(block) (NSWindow, NSEvent) -> Void = { window, event in
            if event.eventNumber != ownEventNumber { original(window, selector, event) }
        }
        method_setImplementation(method, imp_implementationWithBlock(drag))
    }

    /// The window that a mouse-down of the driver goes to, while AppKit handles it.
    fileprivate static weak var pressedWindow: NSWindow?

    /// A press in a window of an app in the background orders that window in front of every window on the screen:
    /// AppKit's mouse-down handler asks the window server for the window's deferred ordering, and the window server
    /// allows it while the user works in the app whose shell started the run. The App Window then covers the user's
    /// window. `open -g`, `preventWindowOrdering` and `shouldDelayWindowOrdering` do not stop it. The handler asks the
    /// window `_allowsOrdering` first, so the window that the driver presses answers no while AppKit handles the press.
    /// Every other window, and the same window at any other time, orders as before.
    private static func keepPressedWindowsInPlace() {
        let selector = NSSelectorFromString("_allowsOrdering")
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else {
            return NSLog("muxify test driver: no -[NSWindow _allowsOrdering], a press can order its window in front")
        }
        typealias Allows = @convention(c) (NSWindow, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Allows.self)
        let allows: @convention(block) (NSWindow) -> Bool = { window in
            window === pressedWindow ? false : original(window, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(allows))
    }

    /// Hands a mouse-down of the driver to AppKit with its window held in place (`keepPressedWindowsInPlace`).
    fileprivate static func press(_ event: NSEvent, in window: NSWindow?) {
        pressedWindow = window
        defer { pressedWindow = nil }
        NSApp.sendEvent(event)
    }

    /// The checks read the app through SwiftUI's accessibility tree, and SwiftUI builds it only after an accessibility
    /// client asks the app for something. So the driver asks its own app for its role, as a client, from another
    /// thread: the main thread answers it once the app runs. A request to its own process needs no Accessibility
    /// permission, and once one is answered, SwiftUI builds the tree of every window, the later ones too.
    /// Do not set AXEnhancedUserInterface for this, as VoiceOver does: with it WebKit moves a caret for an arrow key
    /// and does not scroll, so the checks would drive an app that a user without VoiceOver never sees.
    private static func wakeAccessibility() {
        let application = AXUIElementCreateApplication(getpid())
        Thread.detachNewThread {
            var result = AXError.failure
            // Until the app runs its main loop, the request fails at once with kAXErrorNotImplemented.
            for _ in 0..<600 {
                var role: CFTypeRef?
                result = AXUIElementCopyAttributeValue(application, kAXRoleAttribute as CFString, &role)
                if result == .success { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
            NSLog("muxify test driver: the app did not answer its own accessibility request: AXError %d", result.rawValue)
        }
    }

    /// The driver only runs against a throwaway tmux server: TMUX_TMPDIR must
    /// sit inside the sandbox root (the driver folder's parent) and TMUX, which
    /// tmux prefers over TMUX_TMPDIR, must be unset.
    private static func sandboxViolation(folder: URL, environment: [String: String]) -> String? {
        if environment["TMUX"] != nil { return "TMUX is set, so tmux would use that server" }
        guard let tmpdir = environment["TMUX_TMPDIR"], !tmpdir.isEmpty else {
            return "TMUX_TMPDIR is not set, so tmux would use the default server"
        }
        let root = folder.deletingLastPathComponent().resolvingSymlinksInPath().path
        let tmux = URL(fileURLWithPath: tmpdir).resolvingSymlinksInPath().path
        if root == "/" || !tmux.hasPrefix(root + "/") {
            return "TMUX_TMPDIR \(tmux) is not inside the sandbox root \(root)"
        }
        return nil
    }

    private static var lastTick = Date()

    /// Writes a sample of the process to `stall-<n>.txt` in the driver folder when the main run loop has
    /// not reached the poll timer for two seconds, so a driver timeout leaves the main thread's stack behind.
    private static func watchStalls(_ folder: URL) {
        DispatchQueue.global(qos: .utility).async {
            var count = 0
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let late = Date().timeIntervalSince(lastTick)
                guard late > 2 else { continue }
                count += 1
                let path = folder.appendingPathComponent("stall-\(count).txt").path
                NSLog("muxify test driver: main thread late by %.1f s, sampling to %@", late, path)
                let sample = Process()
                sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                sample.arguments = [String(getpid()), "2", "-mayDie", "-file", path]
                try? sample.start().wait()
            }
        }
    }

    private static func poll(_ folder: URL) {
        lastTick = Date()
        if let pending {
            if let result = pending.step() { answer(result, nonce: pending.nonce, in: folder); self.pending = nil }
            return
        }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("command.json")),
              let command = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (command["pid"] as? Int).map(Int32.init) == getpid(),
              let nonce = command["nonce"] as? String, nonce != lastNonce
        else { return }
        lastNonce = nonce
        // A check that acts while a command runs, as one that starts a `watch` and then the change it watches, waits
        // for this file to name its nonce.
        try? nonce.write(to: folder.appendingPathComponent("taken"), atomically: true, encoding: .utf8)
        if command["reveal"] as? Bool == true, let target = command["target"] as? String, !target.isEmpty {
            pending = Reveal(nonce: nonce, target: target, command: command)
            return
        }
        if command["command"] as? String == "dump", let hold = command["hold"] as? Double {
            pending = Changed(nonce: nonce, after: command["after"] as? Int, hold: hold)
            return
        }
        if let watched = command["watch"] as? [String], !watched.isEmpty {
            pending = Watch(nonce: nonce, watched: watched, seconds: command["watch_seconds"] as? Double ?? 1, command: command)
            return
        }
        if ["drag", "click", "hover"].contains(command["command"] as? String), SidebarPagerMotion.isMoving {
            pending = Settle(nonce: nonce, command: command)
            return
        }
        if ["drag", "click"].contains(command["command"] as? String) {
            pending = Drag(nonce: nonce, command: command)
            return
        }
        if command["command"] as? String == "stall", command["busy"] as? Bool == true {
            pending = Spin(nonce: nonce, seconds: command["seconds"] as? Double ?? 1)
            return
        }
        if command["command"] as? String == "scroll", command["wheel"] as? Bool == true {
            pending = Wheel(nonce: nonce, command: command)
            return
        }
        if command["command"] as? String == "scroll", command["by"] != nil {
            pending = ScrollSteps(nonce: nonce, command: command)
            return
        }
        let started = Date()
        answer(run(command), nonce: nonce, in: folder)
        let took = Date().timeIntervalSince(started)
        if took > 1 {
            NSLog("muxify test driver: %@ %@ took %.1f s", command["command"] as? String ?? "", command["target"] as? String ?? "", took)
        }
    }

    private static func terminal(in view: NSView?) -> TerminalSurfaceView? {
        guard let view else { return nil }
        if let panes = view as? NativePanes { return MainActor.assumeIsolated { panes.activeSurface } }
        return view as? TerminalSurfaceView ?? view.subviews.lazy.compactMap(terminal).first
    }

    private static func answer(_ result: [String: Any], nonce: String, in folder: URL) {
        var result = result
        result["nonce"] = nonce
        if let json = try? JSONSerialization.data(withJSONObject: result) {
            try? json.write(to: folder.appendingPathComponent("result.json"), options: .atomic)
        }
    }

    /// A command that takes more than one tick: it answers once `step` returns its result.
    private protocol Steps: AnyObject {
        var nonce: String { get }
        func step() -> [String: Any]?
    }

    private static var pending: Steps?

    /// A `stall` with `busy`: a thread off the main thread spins for `seconds`, a Burst of CPU for Diagnostics to
    /// catch with no freeze. It answers when the spin ends.
    private final class Spin: Steps {
        let nonce: String
        private let done = OSAllocatedUnfairLock(initialState: false)

        init(nonce: String, seconds: Double) {
            self.nonce = nonce
            let until = ProcessInfo.processInfo.systemUptime + seconds
            let done = done
            Thread.detachNewThread {
                while ProcessInfo.processInfo.systemUptime < until {}
                done.withLock { $0 = true }
            }
        }

        func step() -> [String: Any]? {
            done.withLock { $0 } ? ["rows": [], "pressed": true] : nil
        }
    }

    /// The rows of the last dump that a `Changed` read, and its generation, which grows each time a dump differs from
    /// the one before. The harness sends back the generation that it saw.
    private static var changedRows: [[String: String]] = []
    private static var generation = 0

    /// A `dump` with `hold`: the harness's wait on the UI. It answers as soon as the dump differs from the one of
    /// generation `after`, which the harness saw last, or at once with no `after`. So the harness reads a dump only when
    /// the UI changed. It dumps again every 0.1 s, or after twice the time that the last dump took, when that is longer,
    /// so a slow dump leaves the main thread free most of the time. After `hold` seconds it answers the same dump, as
    /// the harness's predicate can also read tmux or a file.
    private final class Changed: Steps {
        let nonce: String
        private let after: Int?
        private let until: Date
        private var next = Date.distantPast

        init(nonce: String, after: Int?, hold: TimeInterval) {
            self.nonce = nonce
            self.after = after
            until = Date().addingTimeInterval(hold)
        }

        func step() -> [String: Any]? {
            let started = Date()
            guard started >= next else { return nil }
            let rows = TestDriver.dump().map(\.row)
            if rows != changedRows {
                changedRows = rows
                generation += 1
            }
            let now = Date()
            if generation != after || now >= until { return ["rows": rows, "pressed": true, "generation": generation] }
            next = now.addingTimeInterval(max(0.1, 2 * now.timeIntervalSince(started)))
            return nil
        }
    }

    /// A `click`, `drag` or `hover` that comes while the Sidebar slides between Topics and Sessions waits until the
    /// page is at rest: these aim at the centre of the target's frame, and a dump mid-slide gives a frame that the
    /// row has left by the time the event comes. After two seconds, times the time scale, the command runs anyway.
    private final class Settle: Steps {
        let nonce: String
        private let command: [String: Any]
        private let started = Date()
        private var drag: Drag?

        init(nonce: String, command: [String: Any]) {
            self.nonce = nonce
            self.command = command
        }

        func step() -> [String: Any]? {
            if let drag { return drag.step() }
            if SidebarPagerMotion.isMoving, Date().timeIntervalSince(started) < 2 * TestDriver.timeScale { return nil }
            guard ["drag", "click"].contains(command["command"] as? String) else { return TestDriver.run(command) }
            drag = Drag(nonce: nonce, command: command)
            return nil
        }
    }

    /// `click` presses the target at its centre and lets go there, without moving: a plain click of the mouse.
    /// The option `command_key` holds ⌘ through the click, as a ⌘-click does. `count: 2` makes it a whole double-click:
    /// a press and a release with a click count of 1, then a press and a release with a click count of 2, as the mouse
    /// sends them. `at: [x, y]` aims at that point in screen points, the space of `accessibilityFrame`, in place of the
    /// target's centre; the target may then be empty.
    /// `drag` presses the target, moves to the element named by `text` and lets go there: in its upper quarter,
    /// or its lower quarter with the option `edge: "bottom"`. The option `inset` lets go that many points from that edge
    /// of the element in place of its quarter, and `hold` rests there for that many seconds, with no event, before it
    /// lets go, as a user who holds a card at the edge of a list. The result's `held` has the rows just before it lets go,
    /// what the user sees while the card is still in the hand. With the option `via`, it first moves to the same quarter
    /// of the element that `via` names, as a user who changes their mind on the way, and rests there. A destination that
    /// does not show yet, such as a Benched card that the drag shows, is waited for at `via`. Each tick hands one mouse event to
    /// the app, past its event monitors as a real click goes, but never through the window server, so the pointer does
    /// not move. The app stays in the background, so the window is not key: only a gesture that takes the first click
    /// (`takesFirstClick` in SidebarView) follows, and a system drag session would follow the real pointer instead.
    private final class Drag: Steps {
        let nonce: String
        /// The command until the first step aims at its target.
        private var command: [String: Any]?
        private weak var window: NSWindow?
        private var moves: [(type: NSEvent.EventType, point: NSPoint)] = []
        private let modifierFlags: NSEvent.ModifierFlags
        /// The presses so far: the click count of the latest press and of its release.
        private var presses = 0
        private var pressed = false
        /// The destination that the drag goes on to after its rest at `via`; `frame` is nil until the destination shows.
        private var pendingDestination: (identifier: String, bottom: Bool, frame: NSRect?)?
        private var lastPoint: NSPoint?
        private var inset: CGFloat?
        private var hold: TimeInterval = 0
        private var heldUntil: Date?
        private var heldRows: [[String: String]]?
        /// When the drag came to `via`. It waits there half a second, so the Bench that it opens comes to rest, and then
        /// until the destination shows, for at most `viaWait` seconds times the time scale: a busy Mac shows a Benched
        /// card late, and a drag that let go before it showed would let go on the line.
        private var arrivedAtVia: Date?
        private static let viaRest: TimeInterval = 0.5
        private static let viaWait: TimeInterval = 5

        init(nonce: String, command: [String: Any]) {
            self.nonce = nonce
            self.command = command
            modifierFlags = command["command_key"] as? Bool == true ? .command : []
        }

        /// Reads where the target is and plans the moves. The press goes in the same tick: the header or a list can
        /// lay out again between two ticks, and the press would land where the target was.
        private func aim(_ command: [String: Any]) {
            let elements = TestDriver.dump()
            func frame(_ identifier: String?) -> NSRect? {
                guard let identifier else { return nil }
                return ((elements.first { $0.row["accessibilityIdentifier"] == identifier }?.object)?
                    .value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
            }
            if command["command"] as? String == "click" {
                let at = (command["at"] as? [Double]).flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
                guard let start = at ?? frame(command["target"] as? String).map({ NSPoint(x: $0.midX, y: $0.midY) }) else { return }
                let windows = NSApp.windows.filter { $0.isVisible && $0.frame.contains(start) }
                // A point can lie in two windows that overlap: it goes to the front one, as a real click does.
                guard let window = at == nil ? windows.first : windows.min(by: { $0.orderedIndex < $1.orderedIndex }) else { return }
                self.window = window
                let count = max(1, command["count"] as? Int ?? 1)
                moves = Array(repeating: [(.leftMouseDown, start), (.leftMouseUp, start)], count: count).flatMap { $0 }
                pressed = true
                return
            }
            guard let source = frame(command["target"] as? String),
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(NSPoint(x: source.midX, y: source.midY)) })
            else { return }
            let start = NSPoint(x: source.midX, y: source.midY)
            let via = frame(command["via"] as? String)
            let bottom = command["edge"] as? String == "bottom"
            let inset = (command["inset"] as? Double).map { CGFloat($0) }
            self.inset = inset
            hold = command["hold"] as? Double ?? 0
            let destination = frame(command["text"] as? String)
            guard via != nil || command["via"] == nil, destination != nil || via != nil,
                  let identifier = command["text"] as? String else { return }
            self.window = window
            let viaY = via.map { Self.dropY(in: $0, bottom: bottom, inset: inset) }
            var points = [start]
            if let stopY = viaY ?? destination.map({ Self.dropY(in: $0, bottom: bottom, inset: inset) }) {
                points += Self.leg(from: start, to: stopY)
            }
            moves = [(.leftMouseDown, start)] + points.dropFirst().map { (.leftMouseDragged, $0) }
            if via != nil {
                // The frame from the drag's start: a destination that the drag lifts follows the pointer since.
                pendingDestination = (identifier, bottom, destination)
            } else {
                moves.append((.leftMouseUp, points.last!))
            }
            pressed = true
        }

        /// Screen points grow upward, so the upper quarter is near maxY.
        private static func dropY(in frame: NSRect, bottom: Bool, inset: CGFloat?) -> CGFloat {
            let inset = inset ?? frame.height / 4
            return bottom ? frame.minY + inset : frame.maxY - inset
        }

        private static func leg(from: NSPoint, to stopY: CGFloat) -> [NSPoint] {
            (1...8).map { NSPoint(x: from.x, y: from.y + (stopY - from.y) * CGFloat($0) / 8) }
        }

        /// Whether the press lands on a text view, or on a Chat View row, whose text view comes with the press.
        private static func followsTheMouseInALoop(under point: NSPoint, in window: NSWindow) -> Bool {
            guard let content = window.contentView, let parent = content.superview else { return false }
            let hit = content.hitTest(parent.convert(window.convertPoint(fromScreen: point), from: nil))
            return hit is NSTextView || hit is ChatRowView
        }

        func step() -> [String: Any]? {
            if let command {
                self.command = nil
                aim(command)
            }
            if moves.isEmpty, let pendingDestination, let held = lastPoint {
                let found = pendingDestination.frame.map(NSValue.init(rect:))
                    ?? (TestDriver.dump().first { $0.row["accessibilityIdentifier"] == pendingDestination.identifier }?.object)?
                    .value(forKey: "accessibilityFrame") as? NSValue
                let arrived = arrivedAtVia ?? Date()
                arrivedAtVia = arrived
                let waited = Date().timeIntervalSince(arrived)
                if waited < Self.viaRest || found == nil && waited < Self.viaWait * TestDriver.timeScale {
                    moves = [(.leftMouseDragged, held)]
                    return step()
                }
                self.pendingDestination = nil
                let end = found.map { Self.leg(from: held, to: Self.dropY(in: $0.rectValue, bottom: pendingDestination.bottom, inset: inset)) } ?? []
                moves = end.map { (.leftMouseDragged, $0) } + [(.leftMouseUp, end.last ?? held)]
            }
            if hold > 0, moves.first?.type == .leftMouseUp {
                let until = heldUntil ?? Date().addingTimeInterval(hold)
                heldUntil = until
                if Date() < until { return nil }
            }
            if moves.count == 1, moves.first?.type == .leftMouseUp, heldRows == nil {
                heldRows = TestDriver.dump().map(\.row)
            }
            guard let window, !moves.isEmpty else {
                return ["rows": TestDriver.dump().map(\.row), "pressed": pressed, "held": heldRows ?? []]
            }
            func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: point), modifierFlags: modifierFlags,
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                   eventNumber: TestDriver.ownEventNumber, clickCount: max(presses, 1),
                                   pressure: type == .leftMouseUp ? 0 : 1)
            }
            let (type, point) = moves.removeFirst()
            lastPoint = point
            if type == .leftMouseDown { presses += 1 }
            let current = event(type, at: point)
            // A text field or a text view follows the mouse in a loop of its own until the mouse up comes from the queue,
            // and a timer does not run in that loop: the rest of the path goes to the queue before the press.
            // Each queued press counts as it is queued, so the second press of a double-click carries click count 2.
            if type == .leftMouseDown, moves.first?.type == .leftMouseUp || Self.followsTheMouseInALoop(under: point, in: window) {
                let rest = moves
                moves = []
                for move in rest {
                    if move.type == .leftMouseDown { presses += 1 }
                    event(move.type, at: move.point).map { NSApp.postEvent($0, atStart: false) }
                }
            }
            if type == .leftMouseDown { current.map { TestDriver.press($0, in: window) } } else { current.map(NSApp.sendEvent) }
            return nil
        }
    }

    /// A command with `reveal: true` first brings its target into view. A lazy
    /// list builds only the rows it shows, so a row far down is absent from the
    /// accessibility tree until the list scrolls to it. Each tick scrolls one
    /// scroll view of the visible windows half a page further, from the top,
    /// until the target shows; then the target is moved to the top of its scroll
    /// view, so the rows that follow it show too, and the command runs.
    private final class Reveal: Steps {
        let nonce: String
        let target: String
        let command: [String: Any]
        private let scrollViews: [NSScrollView]
        private var index = 0
        private var offset: CGFloat = -1
        private var aligned = false
        private var ticks = 0

        init(nonce: String, target: String, command: [String: Any]) {
            self.nonce = nonce
            self.target = target
            self.command = command
            scrollViews = NSApp.windows.filter(\.isVisible).flatMap { Self.scrollViews(in: $0.contentView) }
                .filter { $0.documentView.map { $0.bounds.height > $0.visibleRect.height } == true }
        }

        /// The result once the command has run, nil while the target is still out of view.
        func step() -> [String: Any]? {
            ticks += 1
            if let element = TestDriver.dump().first(where: { $0.row["accessibilityIdentifier"] == target })?.object {
                // A row of a tall lazy item, such as an open card, is in the tree while it is still out of view,
                // so the scroll view that holds it is the one in the same column when none shows it yet.
                guard !aligned, let frame = (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue,
                      let scrollView = scrollViews.first(where: { screenFrame(of: $0)?.intersects(frame) == true })
                          ?? scrollViews.first(where: { screenFrame(of: $0).map { $0.minX...$0.maxX ~= frame.midX } == true }),
                      let clip = screenFrame(of: scrollView) else { return TestDriver.run(command) }
                aligned = true
                scroll(scrollView, by: clip.maxY - frame.maxY)
                return nil
            }
            guard ticks < 500, index < scrollViews.count else { return TestDriver.run(command) }
            let scrollView = scrollViews[index]
            let visible = scrollView.contentView.bounds.height
            let end = (scrollView.documentView?.bounds.height ?? 0) - visible
            if offset >= end {
                index += 1
                offset = -1
                return nil
            }
            offset = offset < 0 ? 0 : min(offset + visible / 2, end)
            scroll(scrollView, to: offset)
            return nil
        }

        private func screenFrame(of scrollView: NSScrollView) -> NSRect? {
            let clip = scrollView.contentView
            return scrollView.window?.convertToScreen(clip.convert(clip.bounds, to: nil))
        }

        private func scroll(_ scrollView: NSScrollView, by delta: CGFloat) {
            let flipped = scrollView.documentView?.isFlipped ?? true
            scroll(scrollView, to: scrollView.contentView.bounds.origin.y + (flipped ? delta : -delta))
        }

        private func scroll(_ scrollView: NSScrollView, to y: CGFloat) {
            let end = max(0, (scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: min(max(0, y), end)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private static func scrollViews(in view: NSView?) -> [NSScrollView] {
            guard let view, !view.isHidden else { return [] }
            return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
    }

    /// The option `watch` runs a command and then reads the frames of the elements it names after each pass of the main
    /// run loop, for `watch_seconds`. A run loop observer that comes after Core Animation's commit sees each layout
    /// that is drawn, so a view that is somewhere else for one frame shows in the answer. It answers `frames`: for each
    /// identifier, its frames (x, y, width, height in screen points) in the order they came, each once until it changes,
    /// and `appeared`: for each identifier, the Unix time of the first drawn frame that had it, to time a view's arrival.
    /// A `drag` or `click` takes many ticks: the frames come from its whole path, and `watch_seconds` count from its end.
    private final class Watch: Steps {
        let nonce: String
        private let watched: [String]
        private let seconds: TimeInterval
        private var until: Date
        private var gesture: Steps?
        private var result: [String: Any] = [:]
        private var objects: [String: NSObject] = [:]
        private var frames: [String: [[Double]]] = [:]
        private var appeared: [String: Double] = [:]
        private var observer: CFRunLoopObserver?

        init(nonce: String, watched: [String], seconds: Double, command: [String: Any]) {
            self.nonce = nonce
            self.watched = watched
            self.seconds = seconds
            until = Date().addingTimeInterval(seconds)
            sample()
            var command = command
            command["watch"] = nil
            if ["drag", "click"].contains(command["command"] as? String) {
                gesture = Drag(nonce: nonce, command: command)
            } else if command["command"] as? String == "scroll", command["wheel"] as? Bool == true {
                gesture = Wheel(nonce: nonce, command: command)
            } else {
                result = TestDriver.run(command)
            }
            sample()
            // After the commit observer (order 2 000 000), so each sample is the layout of a frame that is drawn.
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 3_000_000) {
                [weak self] _, _ in self?.sample()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.observer = observer
        }

        func step() -> [String: Any]? {
            if let gesture {
                guard let done = gesture.step() else { return nil }
                result = done
                self.gesture = nil
                until = Date().addingTimeInterval(seconds)
            }
            guard Date() >= until else { return nil }
            if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
            observer = nil
            result["frames"] = frames
            result["appeared"] = appeared
            result["rows"] = TestDriver.dump().map(\.row)
            return result
        }

        private func sample() {
            // The time of this frame, before the dump that finds a new element, which can take long in a big tree.
            let now = Date().timeIntervalSince1970
            if watched.contains(where: { objects[$0] == nil }) {
                for element in TestDriver.dump() {
                    if let identifier = element.row["accessibilityIdentifier"], watched.contains(identifier) {
                        objects[identifier] = element.object
                    }
                }
            }
            for identifier in watched {
                guard let frame = (objects[identifier]?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { continue }
                let value = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
                if appeared[identifier] == nil { appeared[identifier] = now }
                if frames[identifier]?.last != value { frames[identifier, default: []].append(value) }
            }
        }
    }

    private static func run(_ command: [String: Any]) -> [String: Any] {
        let name = command["command"] as? String ?? ""
        let target = command["target"] as? String ?? ""
        let text = command["text"] as? String ?? ""
        var pressed = false
        if name == "snapshot" { return ["rows": [], "pressed": snapshot(of: target, to: text)] }
        if name == "hover" { return ["rows": [], "pressed": hover(target, at: command["at"] as? [Double])] }
        if name == "scroll" { return ["rows": [], "pressed": scroll(target, fromEnd: command["from_end"] as? Double ?? 0)] }
        if name == "links" { return ["rows": [], "pressed": true, "links": links] }
        if name == "counts" {
            let counts = BodyCount.counts
            if command["reset"] as? Bool == true { BodyCount.reset() }
            return ["rows": [], "pressed": true, "counts": counts, "dropped_pointer_events": droppedPointerEvents]
        }
        // The Diagnostics log writes on its own queue, so a check that reads the file right after an action can miss the
        // action's line. After this answer, the file has every line written before the command.
        if name == "flush_log" { return ["rows": [], "pressed": Diagnostics.flush()] }
        // Blocks the main thread for `seconds`, a freeze for Diagnostics to catch.
        if name == "stall" {
            Thread.sleep(forTimeInterval: command["seconds"] as? Double ?? 1)
            return ["rows": [], "pressed": true]
        }
        // Logs `text` as an error to the system log only, `count` times, as WebKit and other system frameworks do in the app.
        if name == "system_error" {
            let system = Logger(subsystem: "dev.muxify.test-driver", category: "system_error")
            for _ in 0..<(command["count"] as? Int ?? 1) { system.error("\(text, privacy: .public)") }
            return ["rows": [], "pressed": !text.isEmpty]
        }
        // Holds the Local link's Git View read named `text`, such as `history`, back for `seconds` before it runs; 0 lets
        // it run at once again.
        if name == "git_delay" {
            let seconds = command["seconds"] as? Double ?? 0
            gitDelays[text] = seconds > 0 ? seconds : nil
            return ["rows": [], "pressed": !text.isEmpty]
        }
        // Performs a Ghostty keybind action, such as `quit`, on the first Terminal, as its key does.
        if name == "binding" {
            let surface = NSApp.windows.lazy.compactMap { terminal(in: $0.contentView) }.first
            surface?.performBinding(text)
            return ["rows": [], "pressed": surface != nil]
        }
        // Performs a Muxify keybind action, such as `split_pane_right`, on the first App Window, as its key does: only
        // while the side it requires has Focus. False for an unknown name or an action that the Focus does not allow.
        if name == "keybind" {
            let store = NSApp.windows.lazy.compactMap { ($0.windowController as? AppWindowController)?.workspaceStore }.first
            guard let action = ConfigAction(rawValue: text), let store else { return ["rows": [], "pressed": false] }
            // The driver answers on the main run loop's timer.
            return ["rows": [], "pressed": MainActor.assumeIsolated { store.performKeybind(action) }]
        }
        // Tells the App Window that it became key, as macOS does when the user brings it to the front. The app stays
        // behind, so the check takes no focus from the user.
        if name == "key" {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }) else {
                return ["rows": [], "pressed": false]
            }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
            return ["rows": [], "pressed": true]
        }
        // Sets the size of the first App Window, as a drag of its corner does, and keeps its top left corner. The answer
        // has the size it had, so that a check can put it back.
        if name == "window_size" {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.windowController is AppWindowController }),
                  let width = command["width"] as? Double, let height = command["height"] as? Double else {
                return ["rows": [], "pressed": false]
            }
            let before = window.frame
            window.setFrame(NSRect(x: before.minX, y: before.maxY - height, width: width, height: height), display: true)
            return ["rows": [], "pressed": true, "size": [Double(before.width), Double(before.height)]]
        }
        // The main menu bar as data, each menu with the items it updates before it opens, without opening one.
        if name == "menus" {
            guard let mainMenu = updatedMainMenu() else { return ["rows": [], "pressed": false] }
            return ["rows": [], "pressed": true, "menus": menuRows(of: mainMenu)]
        }
        // Performs the main menu item at the title path `path`, such as ["File", "New Muxify Window"], without opening a menu.
        if name == "menu" {
            let path = command["path"] as? [String] ?? []
            guard let item = updatedMainMenu().flatMap({ menuItem(at: path, in: $0) }) else {
                return ["rows": [], "pressed": false, "error": "no menu item " + path.joined(separator: " › ")]
            }
            return ["rows": [], "pressed": perform(item)]
        }
        // Types `text` into the first App Window, one key down for each character, at the view that has Focus there. The
        // window stays behind: it needs no key window and no real key.
        if name == "type" {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.windowController is AppWindowController }) else {
                return ["rows": [], "pressed": false]
            }
            for character in text.map(String.init) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                   context: nil, characters: character, charactersIgnoringModifiers: character,
                                                   isARepeat: false, keyCode: character == "\r" ? 36 : 0) else { continue }
                window.sendEvent(event)
            }
            return ["rows": [], "pressed": true]
        }
        // The text that the first App Window's first responder has selected, and what its Copy puts on the pasteboard: the
        // action ⌘C sends, sent to that responder directly, as the window is not key. The pasteboard has what it had again after.
        if name == "copy_selection" {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.windowController is AppWindowController }) else {
                return ["rows": [], "pressed": false]
            }
            var result: [String: Any] = ["rows": [], "pressed": true]
            let responder = window.firstResponder
            result["responder"] = responder.map { String(describing: type(of: $0)) } ?? ""
            if let view = responder as? NSTextView {
                result["selected"] = (view.string as NSString).substring(with: view.selectedRange())
            }
            let pasteboard = NSPasteboard.general
            let before = pasteboard.pasteboardItems?.map { item in
                Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
            } ?? []
            pasteboard.clearContents()
            result["sent"] = responder.map { $0.responds(to: #selector(NSText.copy(_:))) && NSApp.sendAction(#selector(NSText.copy(_:)), to: $0, from: nil) } ?? false
            result["copied"] = pasteboard.string(forType: .string) ?? ""
            pasteboard.clearContents()
            for saved in before {
                let item = NSPasteboardItem()
                for (type, data) in saved { item.setData(data, forType: type) }
                pasteboard.writeObjects([item])
            }
            return result
        }
        if name == "responder" {
            let classes = NSApp.windows.filter(\.isVisible).compactMap { $0.firstResponder.map { String(describing: type(of: $0)) } }
            // A first responder that is a field editor: its frame, the part of it that its field shows, and the
            // field's frame, all in the field's points. An editor taller than its field draws text the field cuts off.
            let editors: [[String: String]] = NSApp.windows.filter(\.isVisible).compactMap { window in
                guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
                let field = editor.delegate as? NSTextField
                return ["frame": NSStringFromRect(editor.frame), "visible": NSStringFromRect(editor.visibleRect),
                        "field": NSStringFromRect(field?.frame ?? .zero),
                        "identifier": field?.cell?.accessibilityIdentifier() ?? field?.accessibilityIdentifier() ?? ""]
            }
            return ["rows": [], "pressed": true, "responders": classes, "editors": editors]
        }
        let elements = (command["window"] as? Int).map { number in dump(NSApp.windows.filter { $0.windowNumber == number }) } ?? dump()
        for element in elements {
            let object = element.object
            let identifier = element.row["accessibilityIdentifier"]
            if identifier == target {
                switch name {
                case "action":
                    pressed = performCustomAction(named: text, on: object) || pressed
                case "set" where object.responds(to: Selectors.setValue):
                    // A field with keyboard focus shows its field editor; a value set behind it never
                    // reaches the SwiftUI binding, so the editor takes the text and reports the change.
                    // The element is the field's cell; the field is its control view.
                    let field = object as? NSTextField ?? (object as? NSCell)?.controlView as? NSTextField
                    if let textView = object as? NSTextView {
                        // A text view of its own, such as the Chat View's input: it reports the change as typing does.
                        textView.string = text
                        textView.didChangeText()
                    } else if let editor = field?.currentEditor() as? NSTextView {
                        if command["paste"] as? Bool == true {
                            // As ⌘V: the text goes in at the caret, which moves after it.
                            editor.insertText(text, replacementRange: editor.selectedRange())
                        } else {
                            editor.string = text
                            editor.didChangeText()
                        }
                    } else {
                        _ = object.perform(Selectors.setValue, with: text)
                        // A field without keyboard focus, hidden or not: its binding hears only its delegate, as when the
                        // user types.
                        if let field {
                            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                        }
                    }
                    pressed = true
                case "focus" where object.responds(to: Selectors.setFocused):
                    typealias SetFocused = @convention(c) (NSObject, Selector, Bool) -> Void
                    unsafeBitCast(object.method(for: Selectors.setFocused), to: SetFocused.self)(object, Selectors.setFocused, true)
                    pressed = true
                default: break
                }
            }
            let matches = [identifier, element.row["accessibilityTitle"], element.row["accessibilityLabel"]].contains(target)
            if name == "press", matches {
                pressed = press(object) || pressed
            }
        }
        if name == "press", let item = menuItem(titled: target, in: updatedMainMenu()) {
            pressed = press(item) || pressed
        }
        return ["rows": elements.map(\.row), "pressed": pressed]
    }

    private enum Selectors {
        static let children = NSSelectorFromString("accessibilityChildren")
        static let customActions = NSSelectorFromString("accessibilityCustomActions")
        static let setValue = NSSelectorFromString("setAccessibilityValue:")
        static let setFocused = NSSelectorFromString("setAccessibilityFocused:")
        static let press = NSSelectorFromString("accessibilityPerformPress")
        static let isEnabled = NSSelectorFromString("isAccessibilityEnabled")
        static let rowKeys = ["accessibilityRole", "accessibilityIdentifier", "accessibilityLabel",
                              "accessibilityTitle", "accessibilityValue", "accessibilityHelp"]
    }

    private static func press(_ object: NSObject) -> Bool {
        if let item = object as? NSMenuItem {
            // MainMenu replaces a menu's items each time it fills it, and an item found before the last fill is
            // detached; the live item with the same title takes the press.
            return perform(menuItem(titled: item.title, in: NSApp.mainMenu) ?? item)
        }
        if let button = object as? NSButton ?? (object as? NSButtonCell)?.controlView as? NSButton, button.isEnabled {
            button.performClick(nil)
            return true
        }
        // SwiftUI drops a press on a control that its last drawn frame shows disabled, also when the state that enables it
        // changed already. So the press says that it did not hit, and the check can press again after the next frame. An
        // AppKit view of our own, such as a Chat View row, is not a SwiftUI element: it says that it is disabled and takes
        // the press.
        if !(object is NSView), object.responds(to: Selectors.isEnabled),
           object.value(forKey: "accessibilityEnabled") as? Bool == false {
            return false
        }
        if object.responds(to: Selectors.press) {
            typealias Press = @convention(c) (NSObject, Selector) -> Bool
            if unsafeBitCast(object.method(for: Selectors.press), to: Press.self)(object, Selectors.press) { return true }
        }
        let legacyPress = NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to: legacyPress) else { return false }
        _ = object.perform(legacyPress, with: NSAccessibility.Action.press.rawValue)
        return true
    }

    /// Draws the App Window's layers, and those of its child windows and sheet, into a PNG at `path`, cut to the element with the identifier `target` when
    /// one is named. It goes through no window server capture, so it needs no screen recording permission and
    /// works while the window is behind other apps.
    private static func snapshot(of target: String, to path: String) -> Bool {
        guard !path.isEmpty, let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
              let view = window.contentView?.superview ?? window.contentView, let layer = view.layer else { return false }
        let scale = window.backingScaleFactor
        let size = view.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return false }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        // Child windows, such as a hover label, and a sheet draw over the App Window where they sit on screen.
        for child in (window.childWindows ?? []) + [window.attachedSheet].compactMap({ $0 }) where child.isVisible {
            guard let childLayer = (child.contentView?.superview ?? child.contentView)?.layer else { continue }
            context.saveGState()
            context.translateBy(x: child.frame.minX - window.frame.minX, y: child.frame.minY - window.frame.minY)
            childLayer.render(in: context)
            context.restoreGState()
        }
        guard var image = bitmap.cgImage else { return false }
        if !target.isEmpty {
            guard let screen = (dump().first { $0.row["accessibilityIdentifier"] == target }?.object
                                    .value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return false }
            let frame = window.convertFromScreen(screen)
            let crop = CGRect(x: frame.minX * scale, y: (size.height - frame.maxY) * scale, width: frame.width * scale, height: frame.height * scale)
            guard let cropped = image.cropping(to: crop) else { return false }
            image = cropped
        }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// Scrolls the scroll view under the element so that the end of its content is `fromEnd` points below its bottom
    /// edge, as a scroll by the user leaves it.
    private static func scroll(_ target: String, fromEnd: CGFloat) -> Bool {
        guard let scrollView = scrollView(under: target), let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        let end = max(0, document.bounds.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, end - fromEnd), end)))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// The scroll view whose visible part holds the centre of the element.
    private static func scrollView(under target: String) -> NSScrollView? {
        func scrollViews(in view: NSView?) -> [NSScrollView] {
            guard let view, !view.isHidden else { return [] }
            return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        guard let screen = (dump().first { $0.row["accessibilityIdentifier"] == target }?.object
                                .value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
        return NSApp.windows.filter(\.isVisible).flatMap({ scrollViews(in: $0.contentView) }).first(where: { scrollView in
            let clip = scrollView.contentView
            return scrollView.window.map { $0.convertToScreen(clip.convert(clip.bounds, to: nil)) }?
                .contains(NSPoint(x: screen.midX, y: screen.midY)) == true
        })
    }

    /// `scroll` with `by`: scrolls the scroll view under the element down by `by` points in `steps` equal moves, one on
    /// each tick of the driver, so the app lays out and draws a frame between two moves, as it does under a user's
    /// wheel. It answers with the `seconds` the moves took, which grow with the frames' lag.
    private final class ScrollSteps: Steps {
        let nonce: String
        private let scrollView: NSScrollView?
        private let delta: CGFloat
        private var left: Int
        private let started = Date()

        init(nonce: String, command: [String: Any]) {
            self.nonce = nonce
            scrollView = TestDriver.scrollView(under: command["target"] as? String ?? "")
            let steps = max(1, command["steps"] as? Int ?? 1)
            delta = CGFloat(command["by"] as? Double ?? 0) / CGFloat(steps)
            left = scrollView == nil ? 0 : steps
        }

        func step() -> [String: Any]? {
            guard let scrollView, left > 0 else {
                return ["rows": [], "pressed": scrollView != nil, "seconds": Date().timeIntervalSince(started)]
            }
            left -= 1
            guard let document = scrollView.documentView else { return nil }
            let clip = scrollView.contentView
            let end = max(0, document.bounds.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, clip.bounds.origin.y + delta), end)))
            scrollView.reflectScrolledClipView(clip)
            return nil
        }
    }

    /// `scroll` with `wheel`: a trackpad swipe of `by` points down the scroll view under the element, in `steps` moves,
    /// one each tick, between a began and an ended phase. It goes to the scroll view, not through the window, so the
    /// pointer does not move and the app takes no focus. Unlike the other scrolls, it goes past an end as a user's
    /// swipe does, so the scroll view bounces there if it bounces at all.
    private final class Wheel: Steps {
        let nonce: String
        private let scrollView: NSScrollView?
        private let point: CGPoint
        private var deltas: [CGFloat]
        private var began = false

        init(nonce: String, command: [String: Any]) {
            self.nonce = nonce
            scrollView = TestDriver.scrollView(under: command["target"] as? String ?? "")
            let steps = max(1, command["steps"] as? Int ?? 1)
            deltas = Array(repeating: CGFloat(command["by"] as? Double ?? 0) / CGFloat(steps), count: scrollView == nil ? 0 : steps)
            let clip = scrollView?.contentView
            let screen = clip.flatMap { clip in clip.window?.convertToScreen(clip.convert(clip.bounds, to: nil)) } ?? .zero
            // Core Graphics counts from the top of the main screen.
            point = CGPoint(x: screen.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.midY)
        }

        func step() -> [String: Any]? {
            guard let scrollView else { return ["rows": [], "pressed": false] }
            if !began {
                began = true
                send(0, phase: 1, to: scrollView)
                return nil
            }
            if !deltas.isEmpty {
                send(deltas.removeFirst(), phase: 2, to: scrollView)
                return nil
            }
            send(0, phase: 4, to: scrollView)
            return ["rows": [], "pressed": true]
        }

        /// One event of the swipe: a positive `down` moves the content up, as a swipe up on a trackpad does.
        private func send(_ down: CGFloat, phase: Int64, to scrollView: NSScrollView) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-down.rounded()),
                                      wheel2: 0, wheel3: 0) else { return }
            event.location = point
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(-down))
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            if let event = NSEvent(cgEvent: event) { scrollView.scrollWheel(with: event) }
        }
    }

    /// The tracking areas that the last `hover` entered, with their owners and window, so the next one can exit them.
    private static var hovered: [(owner: NSResponder, area: NSTrackingArea, window: NSWindow)] = []

    /// Puts the pointer on the element, or on the screen point `at` when it has one, for the views under it, without
    /// moving the real pointer: each tracking area that the last `hover` entered gets a synthesized exited event, and
    /// each tracking area under the new point an entered and a moved event. A SwiftUI window has one tracking area for
    /// all its views, and a moved event alone does not end the hover of the view the pointer left, so the pointer leaves
    /// and comes back, and `onHover` follows.
    private static func hover(_ target: String, at: [Double]?) -> Bool {
        let element = { (dump().first { $0.row["accessibilityIdentifier"] == target }?.object
                             .value(forKey: "accessibilityFrame") as? NSValue)?.rectValue }
        guard let screen = at.map({ NSRect(x: $0[0], y: $0[1], width: 0, height: 0) }) ?? element(),
              let parent = NSApp.windows.first(where: { $0.isVisible && !$0.ignoresMouseEvents &&
                  $0.frame.contains(NSPoint(x: screen.midX, y: screen.midY)) }) else { return false }
        // A child panel can cover its App Window at the target, even when NSApp lists the parent first.
        let window = parent.childWindows?.first { $0.isVisible && !$0.ignoresMouseEvents &&
            $0.frame.contains(NSPoint(x: screen.midX, y: screen.midY)) } ?? parent
        let point = window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY))
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: ownEventNumber, clickCount: 0,
                                             pressure: 0) else { return false }
        func crossing(_ type: NSEvent.EventType, _ area: NSTrackingArea, in window: NSWindow) -> NSEvent? {
            NSEvent.enterExitEvent(with: type, location: window.convertPoint(fromScreen: NSPoint(x: screen.midX, y: screen.midY)),
                                   modifierFlags: [], timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                                   eventNumber: 0, trackingNumber: unsafeBitCast(area, to: Int.self), userData: nil)
        }
        var entered: [(owner: NSResponder, area: NSTrackingArea, window: NSWindow)] = []
        var view = window.contentView?.hitTest(window.contentView?.convert(point, from: nil) ?? point)
        while let current = view {
            let local = current.convert(point, from: nil)
            for area in current.trackingAreas where area.rect.contains(local) || area.options.contains(.inVisibleRect) {
                if let owner = area.owner as? NSResponder { entered.append((owner, area, window)) }
            }
            view = current.superview
        }
        // A tracking view behind a row or a Chat View lets that take clicks, so it is outside the hit-test path.
        func collect(_ view: NSView) {
            let local = view.convert(point, from: nil)
            guard !view.isHidden, view.visibleRect.contains(local) else { return }
            if view is SidebarHoverView || view is TerminalHostView, view.bounds.contains(local) {
                for area in view.trackingAreas where area.owner === view && !entered.contains(where: { $0.area === area }) {
                    entered.append((view, area, window))
                }
            }
            for child in view.subviews { collect(child) }
        }
        if let content = window.contentView { collect(content) }
        for left in hovered {
            if let exit = crossing(.mouseExited, left.area, in: left.window) { left.owner.mouseExited(with: exit) }
        }
        for (owner, area, _) in entered {
            guard let enter = crossing(.mouseEntered, area, in: window) else { continue }
            owner.mouseEntered(with: enter)
            if area.options.contains(.mouseMoved) { owner.mouseMoved(with: event) }
        }
        hovered = entered
        NSLog("muxify hover label: driver hover on %@ in %@ %ld: entered %ld tracking areas; visible %d, app active %d, key %d, real pointer events dropped %ld, on screen %@",
              "\(target)", "\(type(of: window))", window.windowNumber, entered.count,
              window.occlusionState.contains(.visible) ? 1 : 0, NSApp.isActive ? 1 : 0, window.isKeyWindow ? 1 : 0,
              droppedPointerEvents, window.screen?.localizedName ?? "none")
        return true
    }

    /// The main menu, after each menu has updated its items as it does before it opens.
    /// MainMenu fills the menus that follow state, and AppKit enables items, only then, so an item that nobody opened can
    /// be out of date.
    private static func updatedMainMenu() -> NSMenu? {
        func update(_ menu: NSMenu) {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            menu.items.compactMap(\.submenu).forEach(update)
        }
        guard let mainMenu = NSApp.mainMenu else { return nil }
        update(mainMenu)
        return mainMenu
    }

    /// The item at the title path: the title of a menu bar item, then the title of an item in each submenu.
    private static func menuItem(at path: [String], in menu: NSMenu) -> NSMenuItem? {
        guard let title = path.first, let item = menu.items.first(where: { $0.title == title }) else { return nil }
        return path.count == 1 ? item : item.submenu.flatMap { menuItem(at: Array(path.dropFirst()), in: $0) }
    }

    /// Performs the item's action as a choice from its open menu does, when it is enabled and still in its menu.
    private static func perform(_ item: NSMenuItem) -> Bool {
        // The app stays in the background, so it has no main window, and an item that acts on the main window, such
        // as Window › Zoom, has no target and is disabled. It acts on the first App Window, as when that window is main.
        if item.target == nil, let action = item.action, NSApp.target(forAction: action, to: nil, from: item) == nil,
           let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) }),
           window.responds(to: action), window.validateUserInterfaceItem(item) {
            return NSApp.sendAction(action, to: window, from: item)
        }
        guard item.isEnabled, let menu = item.menu, menu.index(of: item) >= 0 else {
            NSLog("muxify test driver: menu item %@ refused: enabled=%d menu=%@", item.title, item.isEnabled ? 1 : 0,
                  String(describing: item.menu?.title))
            return false
        }
        menu.cancelTracking()
        menu.performActionForItem(at: menu.index(of: item))
        return true
    }

    /// Each item of the menu in order, with its submenu's items under `items`: a separator, or the title, the key
    /// equivalent and its modifier keys, the enabled and check states, and whether it is hidden or an alternate.
    private static func menuRows(of menu: NSMenu) -> [[String: Any]] {
        let modifiers: [(NSEvent.ModifierFlags, String)] = [(.function, "function"), (.control, "control"), (.option, "option"),
                                                            (.shift, "shift"), (.command, "command")]
        return menu.items.map { item in
            if item.isSeparatorItem { return ["separator": true, "hidden": item.isHidden] }
            var row: [String: Any] = [
                "title": item.title, "key": item.keyEquivalent,
                "modifiers": modifiers.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1),
                "enabled": item.isEnabled, "state": item.state == .on ? "on" : item.state == .mixed ? "mixed" : "off",
                "hidden": item.isHidden, "alternate": item.isAlternate,
            ]
            if let submenu = item.submenu { row["items"] = menuRows(of: submenu) }
            return row
        }
    }

    private static func menuItem(titled title: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title { return item }
            if let found = menuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }

    /// Runs the named custom action (SwiftUI `.accessibilityActions`) the way
    /// VoiceOver does: its handler, or else its target and selector.
    private static func performCustomAction(named name: String, on object: NSObject) -> Bool {
        guard let action = (value(object, Selectors.customActions) as? [NSAccessibilityCustomAction])?
            .first(where: { $0.name == name }) else { return false }
        if let handler = action.handler { return handler() }
        guard let target = action.target as? NSObject, let selector = action.selector else { return false }
        typealias Perform = @convention(c) (NSObject, Selector, NSAccessibilityCustomAction) -> Bool
        return unsafeBitCast(target.method(for: selector), to: Perform.self)(target, selector, action)
    }

    /// Every element of the visible windows, depth first, as the script sees
    /// them. The main menu is not in it: its accessibility children make SwiftUI
    /// update every menu, which takes seconds under load. `press` finds a menu
    /// item by its title, `menus` reads the menu bar and `menu` chooses an item by its title path.
    /// The elements of `windows`, each visible one's, in order.
    private static func dump(_ windows: [NSWindow] = NSApp.windows) -> [(object: NSObject, row: [String: String])] {
        var objects: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func collect(_ element: Any?) {
            guard let object = element as? NSObject, objects.count <= 2000,
                  seen.insert(ObjectIdentifier(object)).inserted else { return }
            objects.append(object)
            for child in (value(object, Selectors.children) as? [Any]) ?? [] { collect(child) }
        }
        for window in windows where window.isVisible { collect(window) }
        return objects.map { object in
            var row: [String: String] = [:]
            for key in Selectors.rowKeys {
                // An attributed title, such as the header's Environment button's, describes its colour with the
                // address of a CGColor, which changes each time SwiftUI draws the view again. Its text alone keeps a
                // dump the same until the UI changes, so a `Changed` wait does not wake for no change.
                if let value = value(object, NSSelectorFromString(key)) {
                    row[key] = (value as? NSAttributedString)?.string ?? String(describing: value)
                }
            }
            // A struct, which `value` cannot return; key-value coding boxes it. Screen points, origin at the bottom left.
            if object.responds(to: NSSelectorFromString("accessibilityFrame")),
               let frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue {
                row["accessibilityFrame"] = NSStringFromRect(frame)
            }
            // An App Window's number, which `press` takes as `window` to press only what that App Window holds.
            if let window = object as? NSWindow { row["windowNumber"] = String(window.windowNumber) }
            if object.responds(to: NSSelectorFromString("accessibilityActivationPoint")),
               let point = (object.value(forKey: "accessibilityActivationPoint") as? NSValue)?.pointValue {
                row["accessibilityActivationPoint"] = NSStringFromPoint(point)
            }
            return (object, row)
        }
    }

    private static func value(_ object: NSObject, _ selector: Selector) -> Any? {
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
}
#endif
