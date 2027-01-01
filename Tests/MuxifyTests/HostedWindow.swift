import AppKit
import SwiftUI
import WebKit
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// A real view in a real `NSWindow` inside the test process, for a test of what only a drawn view shows: its layout,
/// its accessibility elements and their actions, a field editor, a real WebKit page. A test makes one with a SwiftUI
/// view, with the App Harness's store and clock behind it, or with an AppKit view.
///
/// It never takes focus from the user. The test process is an app whose activation policy is `.prohibited`: it cannot
/// become active, and so none of its windows can become key. The window is never put on screen: AppKit and WebKit
/// lay out and run its views all the same. `HostedWindowTests` proves this.
@MainActor
final class HostedWindow {
    let window: NSWindow
    /// The view that the window shows.
    let root: NSView

    /// Shows `view` at `size`, with `scheduler` as its `\.scheduler`.
    convenience init(_ view: some View, size: NSSize, scheduler: any Scheduler = SystemScheduler.shared,
                     appearance: NSAppearance.Name = .aqua) {
        let host = NSHostingView(rootView: view.environment(\.scheduler, scheduler)
            .frame(width: size.width, height: size.height))
        self.init(host, size: size, appearance: appearance)
    }

    /// Shows a view of the App Window on the store of `app`, with the values the App Window gives its views, as
    /// `ContentView` gives them, and the harness's virtual clock.
    ///
    /// Each change shows at once, with no animation: an animation steps with the display's frames, and a window that is
    /// not on screen gets none, so a view would stay where its animation started.
    convenience init(_ app: AppHarness, size: NSSize, _ content: (WorkspaceStore) -> some View) {
        self.init(content(app.store).modifier(AppWindowEnvironment(store: app.store, config: app.store.config))
                    .transaction { $0.disablesAnimations = true; $0.animation = nil },
                  size: size, scheduler: app.clock)
    }

    init(_ view: NSView, size: NSSize, appearance: NSAppearance.Name = .aqua) {
        _ = NSApplication.shared
        Self.buildAccessibility()
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        root = view
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        // An async test lays it out with `settle()`: the main queue cannot run in its task.
        if withUnsafeCurrentTask(body: { $0 == nil }) { layout() } else { root.layoutSubtreeIfNeeded() }
        // An assistive app reads a window when it opens. A hosting view inside an AppKit view, such as a Sidebar page,
        // builds its elements only once its parent's were read, and else never shows them.
        _ = elements
    }

    /// Takes the view out of the window. A test calls it in its tearDown or a `defer`.
    func close() {
        window.contentView = nil
    }

    /// Lays the view out and runs what SwiftUI and AppKit queued for it, such as the update of a changed model.
    /// Call it from synchronous code; an async test calls `settle()`.
    func layout() {
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        waitForTheMainQueue()
        root.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    /// `layout()` for an async test: it lets the main queue run the queued work by giving up the main actor.
    func settle() async {
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        await Task.yield()
        root.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }

    // MARK: Accessibility

    /// SwiftUI builds the accessibility elements of a hosting view only for an assistive app, which sets this
    /// attribute on the app. Set in the test process, it makes SwiftUI build them here, as the e2e checks read them.
    private static var accessibilityBuilt = false
    static func buildAccessibility() {
        guard !accessibilityBuilt else { return }
        accessibilityBuilt = true
        let setter = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(setter, with: NSNumber(value: true), with: "AXEnhancedUserInterface")
    }

    /// One element of the accessibility tree, as an assistive app reads it.
    struct Element {
        let object: NSObject
        let identifier: String
        let role: String
        let label: String
        let title: String
        let value: String
        let help: String
        /// Its frame in the window's coordinates, with y up.
        let frame: CGRect
        /// Its label, title, value and help, as the e2e checks search them.
        var text: String { [label, title, value, help].filter { !$0.isEmpty }.joined(separator: " | ") }
    }

    /// Every element of the window, depth first.
    var elements: [Element] { Self.elements(of: window) }

    /// Every element of `window`, such as a child panel of a hosted window.
    static func elements(of window: NSWindow) -> [Element] {
        var found: [Element] = []
        func walk(_ object: NSObject, depth: Int) {
            guard depth < 60 else { return }
            if object !== window { found.append(element(object, in: window)) }
            for child in object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return found
    }

    /// The element with the identifier `id`, or nil.
    func element(_ id: String) -> Element? { elements.first { $0.identifier == id } }

    /// The elements whose identifier starts with `prefix`.
    func elements(prefix: String) -> [Element] { elements.filter { $0.identifier.hasPrefix(prefix) } }

    private static func element(_ object: NSObject, in window: NSWindow) -> Element {
        func string(_ key: String) -> String {
            guard object.responds(to: NSSelectorFromString(key)) else { return "" }
            let value = object.value(forKey: key)
            return value as? String ?? (value as? NSAttributedString)?.string ?? (value as? NSNumber)?.stringValue ?? ""
        }
        let screen = (object.responds(to: NSSelectorFromString("accessibilityFrame"))
                      ? (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue : nil) ?? .zero
        return Element(object: object, identifier: string("accessibilityIdentifier"), role: string("accessibilityRole"),
                       label: string("accessibilityLabel"), title: string("accessibilityTitle"),
                       value: string("accessibilityValue"), help: string("accessibilityHelp"),
                       frame: window.convertFromScreen(screen))
    }

    /// Presses the element `id`, as an assistive app does: its button or its press action. Returns whether it took it.
    @discardableResult
    func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let element = element(id) else {
            XCTFail("no element \(id) in \(elements.map(\.identifier).filter { !$0.isEmpty })", file: file, line: line)
            return false
        }
        if let button = element.object as? NSButton ?? (element.object as? NSButtonCell)?.controlView as? NSButton {
            button.performClick(nil)
            return true
        }
        let press = NSSelectorFromString("accessibilityPerformPress")
        guard element.object.responds(to: press) else { return false }
        typealias Press = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(element.object.method(for: press), to: Press.self)(element.object, press)
    }

    /// Performs the element's named accessibility action, as a context menu item that it also offers.
    @discardableResult
    func perform(_ action: String, on id: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let element = element(id) else {
            XCTFail("no element \(id) in \(elements.map(\.identifier).filter { !$0.isEmpty })", file: file, line: line)
            return false
        }
        let actions = element.object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        guard let custom = actions.first(where: { $0.name == action }) else {
            XCTFail("\(id) has no action \(action): \(actions.map(\.name))", file: file, line: line)
            return false
        }
        if let handler = custom.handler { return handler() }
        guard let target = custom.target as? NSObject, let selector = custom.selector else { return false }
        _ = target.perform(selector, with: custom)
        return true
    }

    /// The first view of the type `type` in the window, depth first.
    func view<T: NSView>(_ type: T.Type) -> T? { views(type).first }

    /// Every view of the type `type` in the window, depth first.
    func views<T: NSView>(_ type: T.Type) -> [T] {
        func walk(_ view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(walk) }
        return walk(root)
    }
}
