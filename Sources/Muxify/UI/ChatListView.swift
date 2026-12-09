import AppKit
import MuxifyCore
import SwiftUI

/// The Chat View's list of rows. It is AppKit because it is a long list that scrolls (ADR 0083), laid out with frames. The
/// rows come from `ChatRowItem.rows`: user text, assistant text, a tool call with its result, a sub-agent's thread, a Marker;
/// then the rows of the messages that the user sent and the Transcript does not have yet.
struct ChatListView: NSViewRepresentable {
    let chatView: ChatView
    let entries: [ConversationEntry]
    let markers: [Marker]
    let turns: [Int: TurnSpan]
    /// The Host's list of the Pane's sub-agents, which says how each thread row stands.
    let subagents: [Subagent]?
    let pending: [ChatRowItem]
    /// The conversation's scroll anchor key: a new one starts the list again.
    let anchorKey: String?
    let fontSize: CGFloat

    func makeNSView(context: Context) -> ChatListContainer {
        let container = ChatListContainer(chatView: chatView)
        chatView.keyView = container
        return container
    }

    func updateNSView(_ container: ChatListContainer, context: Context) {
        container.chatView = chatView
        chatView.keyView = container
        container.show(entries, markers, turns: turns, subagents: subagents, pending: pending, of: anchorKey, fontSize: fontSize)
    }
}

/// The scroll view, its rows, the "↓ N new" pill, and the key view of the Chat View: it takes Focus, so typing never reaches
/// the Terminal under it, and hands the keys that type text to the input.
///
/// A row is made once and kept while its item does not change, so an append makes only the new row. While the last row is in
/// view, a new row keeps it there. Else the first row in view stays where it is, also when older rows come in above it, and
/// the pill counts the rows that came after the user left the end.
final class ChatListContainer: NSView {
    var chatView: ChatView
    private let scrollView = NSScrollView()
    private let document = FlippedView()
    private let pill = NSButton()
    private var rows: [ChatRowView] = []
    private var shownKey: String?
    private var fontSize: CGFloat = 13
    /// The rows that the user opened, by identifier.
    private var openRows: Set<String> = []
    /// The Tool groups that the user opened, by key. The Chat View keeps them for each conversation.
    private var openGroups: Set<String> = []
    /// The rows of the last `show`, before the open groups give their members: what a press on a group draws again.
    private var folded: [ChatRowItem] = []
    /// Where the conversation's list goes once it has rows, as the Chat View kept it.
    private var pendingAnchor: ChatScrollAnchor? = .end
    /// The index of the last Entry held.
    private var lastEntry: Int?
    /// What the list held when the user left the end: a row is new when it was not there and is not an older one that a
    /// scroll up loaded, whose Entries come before `from`.
    private var left: (from: Int, rows: Set<String>)?
    private var isLayingOut = false

    private static let margin: CGFloat = 16
    private static let gap: CGFloat = 8
    /// How far a member of an open Tool group stands in from the margin.
    private static let memberIndent: CGFloat = 16
    /// A scroll closer than this to the top asks for older Entries.
    private static let nearTop: CGFloat = 300

    /// What keeps its place in a new layout.
    private enum Keep {
        case end
        /// The row with this identifier, at this distance from the top of the view.
        case row(String, CGFloat)
    }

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
        pill.bezelStyle = .rounded
        pill.controlSize = .regular
        pill.isHidden = true
        pill.target = self
        pill.action = #selector(pillPressed)
        pill.setAccessibilityIdentifier("chat-new-entries")
        addSubview(pill)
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

    /// A key that types text goes to the Chat View's input, with Focus. ⎋ goes back from a sub-agent's conversation to its
    /// parent's. Other keys that no keybind took do nothing, without a beep.
    override func keyDown(with event: NSEvent) {
        if event.characters == "\u{1b}", chatView.thread != nil { return chatView.back() }
        guard Self.typesText(event) else { return }
        chatView.typeIntoInput(event)
    }

    /// Whether the key makes a character or is ↩, with no ⌘: not an arrow, a function key, ⎋ or another control character.
    static func typesText(_ event: NSEvent) -> Bool {
        guard !event.modifierFlags.contains(.command), let first = event.characters?.unicodeScalars.first else { return false }
        if first.value == 0x0d { return true }
        return first.value >= 0x20 && first.value != 0x7f && !(0xF700...0xF8FF).contains(first.value)
    }

    // MARK: Rows

    /// Shows the rows of the conversation that `key` names. A new one starts its list again, at the place the Chat View kept
    /// for it. The same one keeps the rows that did not change.
    func show(_ entries: [ConversationEntry], _ markers: [Marker], turns: [Int: TurnSpan] = [:],
              subagents: [Subagent]?, pending: [ChatRowItem], of key: String?, fontSize: CGFloat) {
        if key != shownKey || fontSize != self.fontSize {
            if key != shownKey {
                pendingAnchor = chatView.anchor(for: key)
                openRows = []
                openGroups = chatView.openGroups(for: key)
                left = nil
            }
            shownKey = key
            self.fontSize = fontSize
            rows.forEach { $0.removeFromSuperview() }
            rows = []
        }
        let items = ChatRowItem.rows(entries: entries, markers: markers, turns: turns)
        folded = ChatToolGroups.grouped(ChatSubagents.settled(items, subagents: subagents)) + pending
        render(keeping: currentKeep(), entries: entries)
    }

    /// Whether the row of `item` shows what is inside: a Tool group by its key, any other row by its identifier.
    private func isOpen(_ item: ChatRowItem) -> Bool {
        if case .toolGroup(let key, _) = item.row { return openGroups.contains(key) }
        return openRows.contains(item.id)
    }

    /// Makes the rows of `folded` with the members of the open groups, and keeps the ones that did not change.
    private func render(keeping keep: Keep?, entries: [ConversationEntry]? = nil) {
        let items = ChatToolGroups.flatten(folded, open: openGroups)
        if case .row = keep, left == nil { leaveEnd() }
        if let entries { lastEntry = entries.last?.entry.index }
        var held = Dictionary(rows.map { ($0.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [ChatRowView] = []
        next.reserveCapacity(items.count)
        for item in items {
            let old = held.removeValue(forKey: item.id)
            if let old, old.item == item, old.isOpen == isOpen(item) {
                next.append(old)
            } else {
                // A row whose item changed, as a tool call that got its result, is made again: the old one goes.
                old?.removeFromSuperview()
                let row = ChatRowView(item: item, isOpen: isOpen(item), fontSize: fontSize) { [weak self] in self?.pressed($0) }
                document.addSubview(row)
                next.append(row)
            }
        }
        held.values.forEach { $0.removeFromSuperview() }
        rows = next
        layOut(keeping: keep)
    }

    private func pressed(_ item: ChatRowItem) {
        switch item.row {
        case .thread(let ref, _, _, _):
            chatView.open(ref)
        case .user(let entry), .assistant(let entry), .command(let entry):
            chatView.loadWhole(entry.entry.index)
        case .commandOutput(let entry), .notice(let entry):
            if toggle(item), entry.clipped != nil { chatView.loadWhole(entry.entry.index) }
        case .pending, .turn:
            break
        case .tool(let call, let result):
            if toggle(item) { [call, result].compactMap { $0 }.filter { $0.clipped != nil }.forEach { chatView.loadWhole($0.entry.index) } }
        case .marker(_, let entry):
            if toggle(item), let entry, entry.clipped != nil { chatView.loadWhole(entry.entry.index) }
        case .toolGroup(let key, _):
            toggleGroup(key)
        }
    }

    /// Opens or closes the Tool group, keeping the rows above it where they are. The Chat View keeps it for the conversation.
    private func toggleGroup(_ key: String) {
        if !openGroups.insert(key).inserted { openGroups.remove(key) }
        chatView.setOpenGroups(openGroups, for: shownKey)
        render(keeping: currentKeep())
    }

    /// Opens or closes the row, keeping the rows above it where they are. Whether it is open now.
    private func toggle(_ item: ChatRowItem) -> Bool {
        let open = openRows.insert(item.id).inserted
        if !open { openRows.remove(item.id) }
        guard let at = rows.firstIndex(where: { $0.item.id == item.id }) else { return open }
        let keep = currentKeep()
        let current = rows[at].item
        rows[at].removeFromSuperview()
        rows[at] = ChatRowView(item: current, isOpen: open, fontSize: fontSize) { [weak self] in self?.pressed($0) }
        document.addSubview(rows[at])
        layOut(keeping: keep)
        return open
    }

    /// SwiftUI sizes this view without asking for a layout, so a new size places the rows at once.
    override func setFrameSize(_ newSize: NSSize) {
        let keep = currentKeep()
        super.setFrameSize(newSize)
        layOut(keeping: keep)
    }

    override func layout() {
        super.layout()
        layOut(keeping: currentKeep())
    }

    /// What the next layout keeps in place: the end while the last row is in view, else the first row in view.
    private func currentKeep() -> Keep? {
        guard pendingAnchor == nil, !rows.isEmpty else { return nil }
        if isAtEnd { return .end }
        let top = scrollView.contentView.bounds.origin.y
        return rows.first { $0.frame.maxY > top }.map { .row($0.item.id, $0.frame.minY - top) }
    }

    private func layOut(keeping keep: Keep?) {
        isLayingOut = true
        defer { isLayingOut = false }
        scrollView.frame = bounds
        let width = scrollView.contentSize.width
        let rowWidth = max(0, width - 2 * Self.margin)
        var y = Self.gap
        for row in rows {
            let indent = row.item.isIndented ? min(Self.memberIndent, rowWidth) : 0
            let height = row.height(for: rowWidth - indent)
            let frame = NSRect(x: Self.margin + indent, y: y, width: rowWidth - indent, height: height)
            if row.frame != frame { row.frame = frame }
            y += height + Self.gap
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y, scrollView.contentSize.height))
        if !rows.isEmpty {
            switch (pendingAnchor, keep) {
            case (.end?, _), (nil, .end?): scrollToEnd()
            case (.offset(let offset)?, _): scrollTo(offset)
            case (nil, .row(let id, let distance)?):
                if let row = rows.first(where: { $0.item.id == id }) { scrollTo(row.frame.minY - distance) }
            case (nil, nil): break
            }
            if pendingAnchor != nil {
                pendingAnchor = nil
                left = nil
            }
            saveAnchor()
        }
        layOutPill()
    }

    // MARK: Scroll

    private var maxOffset: CGFloat { max(0, document.frame.height - scrollView.contentSize.height) }
    private var isAtEnd: Bool { scrollView.contentView.bounds.origin.y >= maxOffset - 8 }

    private func scrollToEnd() { scrollTo(maxOffset) }

    private func scrollTo(_ offset: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), maxOffset)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func saveAnchor() {
        chatView.setAnchor(isAtEnd ? .end : .offset(scrollView.contentView.bounds.origin.y), for: shownKey)
    }

    @objc private func scrolled(_ note: Notification) {
        guard !isLayingOut, pendingAnchor == nil, !rows.isEmpty else { return }
        saveAnchor()
        if isAtEnd {
            left = nil
        } else if left == nil {
            leaveEnd()
        }
        layOutPill()
        if scrollView.contentView.bounds.origin.y < Self.nearTop { chatView.loadOlder() }
    }

    // MARK: "↓ N new"

    private func leaveEnd() {
        left = ((lastEntry ?? -1) + 1, Set(rows.map(\.item.id)))
    }

    private func layOutPill() {
        let count = left.map { left in rows.reduce(0) { $0 + ($1.item.index >= left.from && !left.rows.contains($1.item.id) ? 1 : 0) } } ?? 0
        pill.isHidden = count == 0
        guard count > 0 else { return }
        let title = "↓ \(count) new"
        if pill.title != title { pill.title = title }
        let size = pill.fittingSize
        pill.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: 12, width: size.width, height: size.height)
    }

    @objc private func pillPressed() {
        scrollToEnd()
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { pill.isHidden ? rows : rows + [pill] }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
