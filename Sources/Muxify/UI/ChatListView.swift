import AppKit
import MuxifyCore
import SwiftUI

/// The Chat View's list of rows. It is AppKit because it is a long list that scrolls (ADR 0083), laid out with frames. One
/// plain row for each Entry: user text, assistant text, and one line for each tool call and tool result.
struct ChatListView: NSViewRepresentable {
    let chatView: ChatView
    let entries: [ConversationEntry]
    let paneID: String?
    let fontSize: CGFloat

    func makeNSView(context: Context) -> ChatListContainer {
        let container = ChatListContainer(chatView: chatView)
        chatView.keyView = container
        return container
    }

    func updateNSView(_ container: ChatListContainer, context: Context) {
        container.chatView = chatView
        chatView.keyView = container
        container.show(entries, of: paneID, fontSize: fontSize)
    }
}

/// The scroll view, its rows, and the key view of the Chat View: it takes Focus, so typing never reaches the Terminal under it.
final class ChatListContainer: NSView {
    var chatView: ChatView
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private var rows: [ChatRowView] = []
    private var shownPane: String?
    private var fontSize: CGFloat = 13
    /// Where the Pane's list goes once it has rows, as the Chat View kept it.
    private var pendingAnchor: ChatScrollAnchor? = .end
    private var isLayingOut = false

    private static let margin: CGFloat = 16
    private static let gap: CGFloat = 6

    init(chatView: ChatView) {
        self.chatView = chatView
        super.init(frame: .zero)
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = document
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Focus and keys

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.chatView.keyViewDidAppear() }
    }

    /// A key that types text goes to the terminal, as the Chat View is read-only. Other keys that no keybind took do nothing,
    /// without a beep.
    override func keyDown(with event: NSEvent) {
        guard Self.typesText(event) else { return }
        chatView.typedKey?(event)
    }

    /// Whether the key makes a character or is ↩, with no ⌘: not an arrow, a function key, ⎋ or another control character.
    static func typesText(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command), let first = event.characters?.unicodeScalars.first else { return false }
        if first.value == 0x0d { return true }
        return first.value >= 0x20 && first.value != 0x7f && !(0xF700...0xF8FF).contains(first.value)
    }

    // MARK: Rows

    /// Shows the Entries of `paneID`. A new Pane starts its list again, at the place the Chat View kept for it. The same Pane
    /// keeps its rows that did not change, and stays at the end of the list when it was there.
    func show(_ entries: [ConversationEntry], of paneID: String?, fontSize: CGFloat) {
        if paneID != shownPane || fontSize != self.fontSize {
            if paneID != shownPane { pendingAnchor = chatView.anchor(for: paneID) }
            shownPane = paneID
            self.fontSize = fontSize
            rows.forEach { $0.removeFromSuperview() }
            rows = []
        }
        let followsEnd = pendingAnchor == nil && isAtEnd
        // The first row that differs from what is held: this and every later one is made again.
        var same = 0
        while same < rows.count, same < entries.count, rows[same].entry == entries[same] { same += 1 }
        rows[same...].forEach { $0.removeFromSuperview() }
        rows.removeSubrange(same...)
        for entry in entries[same...] {
            let row = ChatRowView(entry: entry, fontSize: fontSize)
            document.addSubview(row)
            rows.append(row)
        }
        layOut(keepingEnd: followsEnd)
    }

    /// SwiftUI sizes this view without asking for a layout, so a new size places the rows at once.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layOut(keepingEnd: pendingAnchor == nil && isAtEnd)
    }

    override func layout() {
        super.layout()
        layOut(keepingEnd: pendingAnchor == nil && isAtEnd)
    }

    private func layOut(keepingEnd: Bool) {
        isLayingOut = true
        defer { isLayingOut = false }
        scrollView.frame = bounds
        let width = scrollView.contentSize.width
        let rowWidth = max(0, width - 2 * Self.margin)
        var y = Self.gap
        for row in rows {
            let height = row.height(for: rowWidth)
            row.frame = NSRect(x: Self.margin, y: y, width: rowWidth, height: height)
            y += height + Self.gap
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, scrollView.contentSize.height))
        guard !rows.isEmpty else { return }
        switch pendingAnchor {
        case .end?: scrollToEnd()
        case .offset(let offset)?: scrollTo(offset)
        case nil: if keepingEnd { scrollToEnd() }
        }
        pendingAnchor = nil
    }

    // MARK: Scroll

    private var maxOffset: CGFloat { max(0, document.frame.height - scrollView.contentSize.height) }
    private var isAtEnd: Bool { scrollView.contentView.bounds.origin.y >= maxOffset - 8 }

    private func scrollToEnd() { scrollTo(maxOffset) }

    private func scrollTo(_ offset: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), maxOffset)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc private func scrolled(_ note: Notification) {
        guard !isLayingOut, pendingAnchor == nil, !rows.isEmpty else { return }
        chatView.setAnchor(isAtEnd ? .end : .offset(scrollView.contentView.bounds.origin.y), for: shownPane)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { rows }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One Entry as one plain row, drawn from its attributed text.
final class ChatRowView: NSView {
    let entry: ConversationEntry
    private let text: NSAttributedString
    private let fill: Bool
    private let singleLine: Bool

    private static let inset: CGFloat = 10

    init(entry: ConversationEntry, fontSize: CGFloat) {
        self.entry = entry
        let body = entry.entry
        let more = entry.clipped == nil ? "" : " …"
        switch body.role {
        case .user:
            text = NSAttributedString(string: body.text + more, attributes: [.font: NSFont.systemFont(ofSize: fontSize),
                                                                              .foregroundColor: NSColor.labelColor])
            fill = true
            singleLine = false
        case .assistant:
            text = NSAttributedString(string: body.text + more, attributes: [.font: NSFont.systemFont(ofSize: fontSize),
                                                                              .foregroundColor: NSColor.labelColor])
            fill = false
            singleLine = false
        case .toolCall:
            text = NSAttributedString(string: "▸ \(body.tool ?? "tool")  \(Self.oneLine(body.text))",
                                      attributes: [.font: NSFont.monospacedSystemFont(ofSize: fontSize * 0.9, weight: .regular),
                                                   .foregroundColor: NSColor.secondaryLabelColor])
            fill = false
            singleLine = true
        case .toolResult:
            text = NSAttributedString(string: "↳ \(Self.oneLine(body.text))",
                                      attributes: [.font: NSFont.monospacedSystemFont(ofSize: fontSize * 0.9, weight: .regular),
                                                   .foregroundColor: NSColor.tertiaryLabelColor])
            fill = false
            singleLine = true
        }
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    override var isFlipped: Bool { true }

    private var padding: CGFloat { fill ? Self.inset : 0 }

    private func textRect(width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(x: padding, y: padding, width: max(0, width - 2 * padding), height: max(0, height - 2 * padding))
    }

    func height(for width: CGFloat) -> CGFloat {
        let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        if singleLine || text.length == 0 { return ceil((font?.boundingRectForFont.height ?? 16)) }
        let bounds = text.boundingRect(with: NSSize(width: max(1, width - 2 * padding), height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(bounds.height) + 2 * padding
    }

    override func draw(_ dirtyRect: NSRect) {
        if fill {
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let options: NSString.DrawingOptions = singleLine ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : [.usesLineFragmentOrigin]
        text.draw(with: textRect(width: bounds.width, height: bounds.height), options: options)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityIdentifier() -> String { "chat-row-\(entry.entry.index)" }
    override func accessibilityLabel() -> String? { text.string }
}
