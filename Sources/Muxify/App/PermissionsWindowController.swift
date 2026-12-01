import AppKit
import SwiftUI

/// The Permissions window (ADR 0115): one for the app's life, so a second Permissions… brings it forward.
final class PermissionsWindowController: NSWindowController {
    init(model: PermissionsModel) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 640),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Permissions"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PermissionsView(model: model))
        window.center()
        window.setFrameAutosaveName("Permissions")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
