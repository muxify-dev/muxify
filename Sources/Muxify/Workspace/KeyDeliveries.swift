import AppKit

/// The key downs that the app has already delivered. WebKit gives a key down that its page did not take back to the app
/// through `NSApp.sendEvent`, as the same `NSEvent`, and with no key up after it. The key monitor must not count that
/// second delivery as a new press: the Hints and the double tap would then wait for a key up that never comes.
@MainActor
enum KeyDeliveries {
    /// By identity: `NSEvent.isEqual` compares the contents, so a new press of the same key would match an old event.
    private static let seen = NSHashTable<NSEvent>(options: [.weakMemory, .objectPointerPersonality])

    /// True the first time the app delivers `event`, and records it.
    static func isFirst(_ event: NSEvent) -> Bool {
        guard !seen.contains(event) else { return false }
        seen.add(event)
        return true
    }

    /// Records a key down that Muxify makes and gives straight to a view, such as a Vim Key's arrow, so that its
    /// return through `NSApp.sendEvent` is no press either.
    static func sent(_ event: NSEvent) {
        seen.add(event)
    }
}
