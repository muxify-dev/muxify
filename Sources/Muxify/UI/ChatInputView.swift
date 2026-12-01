import AppKit
import SwiftUI

/// The Chat View's input: a text view that grows with its text, up to `maxLines`, then scrolls. It is AppKit, hosted in the
/// SwiftUI panel, because the list hands it a key event that it must take at once, with Focus, and keep its caret: a SwiftUI
/// field gets Focus a turn later and selects all of its text when it gets it.
struct ChatInputView: NSViewRepresentable {
    let chatView: ChatView
    let text: String
    let fontSize: CGFloat

    static let maxLines: CGFloat = 8

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        let textView = ChatInputTextView()
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        // Quotes and dashes that turn typographic break the code and commands that the user sends.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.autoresizingMask = .width
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier("chat-input")
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ChatInputTextView else { return }
        let chatView = chatView
        textView.onChange = { [weak chatView] in chatView?.edit($0) }
        textView.onSend = { [weak chatView] in chatView?.send() }
        textView.onEscape = { [weak chatView] in chatView?.leaveInput() }
        chatView.inputView = textView
        let font = NSFont.systemFont(ofSize: fontSize)
        if textView.font != font { textView.font = font }
        // A new Pane's text, or the text cleared after a send; never the text the user is typing, which is the same.
        if textView.string != text { textView.string = text }
    }

    /// As tall as the text at this width, from one line to `maxLines`.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        let font = NSFont.systemFont(ofSize: fontSize)
        let line = NSLayoutManager().defaultLineHeight(for: font)
        // The text view leaves this much at each side of a line.
        let padding = (nsView.documentView as? NSTextView)?.textContainer?.lineFragmentPadding ?? 5
        // An empty last line, after a line break, takes its own height too.
        let measured = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let height = NSAttributedString(string: measured, attributes: [.font: font])
            .boundingRect(with: NSSize(width: max(1, width - 2 * padding), height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return CGSize(width: width, height: min(max(line, ceil(height)), line * Self.maxLines))
    }
}

/// ↩ sends and ⇧↩ or ⌥↩ makes a new line, as in a chat. ⎋ gives Focus back to the list. While an input method composes,
/// these keys are its own.
final class ChatInputTextView: NSTextView {
    var onChange: ((String) -> Void)?
    var onSend: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { return super.keyDown(with: event) }
        switch event.characters {
        case "\r", "\u{3}":
            if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSend?()
            }
        case "\u{1b}":
            onEscape?()
        default:
            super.keyDown(with: event)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        onChange?(string)
    }
}
