import AppKit
import SwiftUI

/// Empty space that acts as the window's title bar, since the App Window hides its own: a drag moves the window, and a
/// double-click does what the macOS setting "Double-click a window's title bar to" says. It takes the first click, as a
/// title bar does, so both work in a window in the background. The views in front of it, such as the header's
/// controls, keep their clicks. In front of a label that stands for the window's title, such as the header's Session
/// name, it takes the label's clicks too, and shows `toolTip` in place of the label's own, which it covers.
struct WindowDragArea: NSViewRepresentable {
    var toolTip: String?

    func makeNSView(context: Context) -> WindowDragView { WindowDragView() }

    func updateNSView(_ view: WindowDragView, context: Context) {
        view.toolTip = toolTip
    }
}

final class WindowDragView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The view moves the window itself, with performDrag, so AppKit's own window move must not start as well.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return super.mouseDown(with: event) }
        if event.clickCount == 2 {
            TitleBarDoubleClickAction.current.perform(on: window)
        } else {
            window.performDrag(with: event)
        }
    }
}

/// What a double-click on a window's title bar does, from the macOS setting in System Settings › Desktop & Dock. Its
/// value is read from `UserDefaults.standard`, so a launch argument `-AppleActionOnDoubleClick <value>` overrides the
/// user's global setting.
enum TitleBarDoubleClickAction: Equatable {
    /// The window's standard frame, `NSWindow.zoom(_:)`; a second zoom restores the frame from before.
    case zoom
    /// The screen's tiling fill, with the margins of "Tiled windows have margins".
    case fill
    case minimize
    case noAction

    static let defaultsKey = "AppleActionOnDoubleClick"

    /// The setting stores `Maximize`, `Fill`, `Minimize` or `None`. Unset, or a value this does not know, zooms, as
    /// macOS does.
    init(setting: String?) {
        switch setting {
        case "Fill": self = .fill
        case "Minimize": self = .minimize
        case "None": self = .noAction
        default: self = .zoom
        }
    }

    static var current: TitleBarDoubleClickAction {
        TitleBarDoubleClickAction(setting: UserDefaults.standard.string(forKey: defaultsKey))
    }

    func perform(on window: NSWindow) {
        switch self {
        case .zoom: window.zoom(nil)
        case .fill: Self.fill(window)
        case .minimize: window.miniaturize(nil)
        case .noAction: break
        }
    }

    /// AppKit fills a window as its title bar does only through the private `_zoomFill:`, which macOS 14 does not have.
    /// Check the selector before using it, so an OS change cannot crash the app, and zoom when it is missing.
    private static func fill(_ window: NSWindow) {
        let selector = NSSelectorFromString("_zoomFill:")
        guard window.responds(to: selector) else { return window.zoom(nil) }
        // It takes an object, the sender, so NSObject.perform is safe here.
        window.perform(selector, with: nil)
    }
}
