import AppKit

/// An alert that waits until the user presses one of its buttons. Every such alert of the app goes through
/// `present`, so the test bundle, which runs the app's code with no app around it, can replace it in one place
/// and keep the alert off the user's screen.
enum ModalAlert {
    struct Request: Equatable {
        var title: String
        var text: String
        var style: NSAlert.Style = .warning
        var buttons = ["OK"]
    }

    /// Shows the alert and answers the index in `buttons` of the button the user pressed.
    @MainActor static var present: (Request) -> Int = { request in
        let alert = NSAlert()
        alert.messageText = request.title
        alert.informativeText = request.text
        alert.alertStyle = request.style
        request.buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    @MainActor @discardableResult static func show(_ request: Request) -> Int { present(request) }
}
