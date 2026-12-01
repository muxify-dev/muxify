import AppKit
import MuxifyCore

/// What one row of the Chat View shows: one Entry, a tool call with the result that answers it, or a Marker.
enum ChatRow: Equatable {
    case user(ConversationEntry)
    case assistant(ConversationEntry)
    /// A tool call and the result that answers it, joined by `call`. Either can be missing: the result has not come, or the
    /// call is before the first Entry loaded.
    case tool(call: ConversationEntry?, result: ConversationEntry?)
    /// A call that started a sub-agent, and its result.
    case thread(ThreadRef, call: ConversationEntry, result: ConversationEntry?)
    /// A Marker, or a user Entry that the app draws as one (`meta`), or both: a Marker and the Entry right after it that
    /// says what it means, as a compaction's summary.
    case marker(Marker.Kind, entry: ConversationEntry?)
    /// A message that the user sent, which the Transcript does not have yet, with what became of it.
    case pending(text: String, status: String)
}

/// One row with its identity in the list.
struct ChatRowItem: Equatable {
    /// The row's accessibility identifier, which stays while the row changes: `chat-row-<index>` of its first Entry, or
    /// `chat-marker-<before>-<kind>`.
    let id: String
    /// The index of its first Entry, or of the Entry the Marker sits before: rows after the one the user left are new.
    let index: Int
    let row: ChatRow

    /// The rows of the Entries and Markers that a conversation holds. A Marker sits before the Entry its `before` names; one
    /// outside the Entries held is not drawn, as the Entry it explains is not there.
    static func rows(entries: [ConversationEntry], markers: [Marker]) -> [ChatRowItem] {
        guard let first = entries.first?.entry.index, let last = entries.last?.entry.index else { return [] }
        let shown = markers.filter { $0.before >= first && $0.before <= last + 1 }
        var rows: [ChatRowItem] = []
        rows.reserveCapacity(entries.count + shown.count)
        var callRows: [String: Int] = [:]
        var next = 0
        func marker(_ marker: Marker) -> ChatRowItem {
            ChatRowItem(id: "chat-marker-\(marker.before)-\(marker.kind.rawValue)", index: marker.before, row: .marker(marker.kind, entry: nil))
        }
        for entry in entries {
            let body = entry.entry
            while next < shown.count, shown[next].before <= body.index {
                rows.append(marker(shown[next]))
                next += 1
            }
            let id = "chat-row-\(body.index)"
            if let meta = body.meta {
                let kind = meta.markerKind
                if let previous = rows.last, previous.row == .marker(kind, entry: nil), previous.index == body.index {
                    rows[rows.count - 1] = ChatRowItem(id: previous.id, index: previous.index, row: .marker(kind, entry: entry))
                } else {
                    rows.append(ChatRowItem(id: "chat-marker-\(body.index)-\(kind.rawValue)", index: body.index, row: .marker(kind, entry: entry)))
                }
                continue
            }
            switch body.role {
            case .user:
                rows.append(ChatRowItem(id: id, index: body.index, row: .user(entry)))
            case .assistant:
                rows.append(ChatRowItem(id: id, index: body.index, row: .assistant(entry)))
            case .toolCall:
                if let call = body.call { callRows[call] = rows.count }
                let row: ChatRow = body.thread.map { .thread($0, call: entry, result: nil) } ?? .tool(call: entry, result: nil)
                rows.append(ChatRowItem(id: id, index: body.index, row: row))
            case .toolResult:
                guard let call = body.call, let at = callRows.removeValue(forKey: call) else {
                    rows.append(ChatRowItem(id: id, index: body.index, row: .tool(call: nil, result: entry)))
                    continue
                }
                let joined = rows[at]
                switch joined.row {
                case .tool(let callEntry, _): rows[at] = ChatRowItem(id: joined.id, index: joined.index, row: .tool(call: callEntry, result: entry))
                case .thread(let ref, let callEntry, _): rows[at] = ChatRowItem(id: joined.id, index: joined.index, row: .thread(ref, call: callEntry, result: entry))
                default: break
                }
            }
        }
        rows += shown[next...].map(marker)
        return rows
    }
}

extension Entry.Meta {
    /// The Marker that this Entry is drawn as.
    var markerKind: Marker.Kind {
        switch self {
        case .compactSummary: .compacted
        case .interrupt: .aborted
        }
    }
}

extension Marker.Kind {
    /// The words on the Marker's line.
    var title: String {
        switch self {
        case .compacted: "Context compacted"
        case .resumed: "Conversation resumed"
        case .aborted: "Interrupted"
        case .apiError: "API error"
        }
    }
}

/// One row of the Chat View, drawn from a few blocks of attributed text. It counts as `ChatRow` in `BodyCount` each time it
/// is made, and each time it is laid out again for a new width, so a check proves that an append leaves the old rows alone. A row with a tool call, a thread, a Marker that
/// explains itself or a clipped text is pressed: with the mouse, or with its accessibility press.
final class ChatRowView: NSView {
    let item: ChatRowItem
    /// A tool row or a Marker row shows what is inside.
    let isOpen: Bool
    private let blocks: [Block]
    private let press: ((ChatRowItem) -> Void)?
    /// The last width that `height(for:)` laid the blocks out for, and where they went.
    private var laidOut: (width: CGFloat, frames: [NSRect], height: CGFloat)?

    private struct Block {
        enum Style {
            case plain, bubble, code, card, marker
            /// A bubble, dimmed: the user's message that the Transcript does not have yet.
            case pendingBubble

            var isBubble: Bool { self == .bubble || self == .pendingBubble }
        }
        let text: NSAttributedString
        let style: Style
        let singleLine: Bool

        var inset: NSSize {
            switch style {
            case .plain, .marker: .zero
            case .bubble, .pendingBubble, .card: NSSize(width: 10, height: 7)
            case .code: NSSize(width: 8, height: 6)
            }
        }
    }

    private static let blockGap: CGFloat = 4

    init(item: ChatRowItem, isOpen: Bool, fontSize: CGFloat, press: @escaping (ChatRowItem) -> Void) {
        BodyCount.tick("ChatRow")
        self.item = item
        self.isOpen = isOpen
        let style = TextStyle(size: fontSize)
        blocks = Self.blocks(of: item.row, isOpen: isOpen, style: style)
        self.press = Self.isPressable(item.row) ? press : nil
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    // MARK: What it says

    private struct TextStyle {
        let size: CGFloat
        var body: NSFont { .systemFont(ofSize: size) }
        var mono: NSFont { .monospacedSystemFont(ofSize: size * 0.9, weight: .regular) }
        var monoBold: NSFont { .monospacedSystemFont(ofSize: size * 0.9, weight: .semibold) }
        var small: NSFont { .systemFont(ofSize: size * 0.85) }

        func text(_ string: String, _ font: NSFont, _ color: NSColor = .labelColor) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        }
    }

    private static func isPressable(_ row: ChatRow) -> Bool {
        switch row {
        case .tool, .thread: true
        case .marker(_, let entry): entry != nil
        case .user(let entry), .assistant(let entry): entry.clipped != nil
        case .pending: false
        }
    }

    private static func blocks(of row: ChatRow, isOpen: Bool, style: TextStyle) -> [Block] {
        switch row {
        case .user(let entry):
            return [Block(text: clippedText(style.text(entry.entry.text, style.body), entry, style), style: .bubble, singleLine: false)]
        case .pending(let text, let status):
            let right = NSMutableParagraphStyle()
            right.alignment = .right
            let line = NSAttributedString(string: status, attributes: [.font: style.small, .foregroundColor: NSColor.tertiaryLabelColor,
                                                                        .paragraphStyle: right])
            return [Block(text: style.text(text, style.body, .secondaryLabelColor), style: .pendingBubble, singleLine: false),
                    Block(text: line, style: .plain, singleLine: true)]
        case .assistant(let entry):
            return [Block(text: clippedText(markdown(entry.entry.text, style: style), entry, style), style: .plain, singleLine: false)]
        case .tool(let call, let result):
            let name = call?.entry.tool ?? result?.entry.tool ?? "tool"
            let header = NSMutableAttributedString(attributedString: style.text(isOpen ? "▾ " : "▸ ", style.mono, .secondaryLabelColor))
            header.append(style.text(name, style.monoBold, .secondaryLabelColor))
            if !isOpen {
                let summary = call.map { toolSummary($0.entry.text) } ?? firstLine(result?.entry.text ?? "")
                header.append(style.text("  " + summary, style.mono, .tertiaryLabelColor))
                return [Block(text: header, style: .plain, singleLine: true)]
            }
            var blocks = [Block(text: header, style: .plain, singleLine: true)]
            if let call {
                blocks.append(Block(text: clippedText(style.text(pretty(call.entry.text), style.mono, .secondaryLabelColor), call, style),
                                    style: .code, singleLine: false))
            }
            if let result {
                let text = result.entry.text.isEmpty ? "(no output)" : result.entry.text
                blocks.append(Block(text: clippedText(style.text(text, style.mono), result, style), style: .code, singleLine: false))
            } else {
                blocks.append(Block(text: style.text("No result yet", style.small, .tertiaryLabelColor), style: .plain, singleLine: true))
            }
            return blocks
        case .thread(let ref, _, let result):
            let line = NSMutableAttributedString(attributedString: style.text("Sub-agent  ", style.small, .secondaryLabelColor))
            line.append(style.text(ref.title.isEmpty ? ref.kind.displayName : ref.title, .systemFont(ofSize: style.size, weight: .medium)))
            line.append(style.text(result == nil ? "  ·  working  ›" : "  ›", style.small, .secondaryLabelColor))
            return [Block(text: line, style: .card, singleLine: true)]
        case .marker(let kind, let entry):
            let caption = kind.title + (entry == nil ? "" : isOpen ? "  ▾" : "  ▸")
            var blocks = [Block(text: style.text(caption, style.small, .secondaryLabelColor), style: .marker, singleLine: true)]
            if isOpen, let entry {
                blocks.append(Block(text: clippedText(style.text(entry.entry.text, style.small, .secondaryLabelColor), entry, style),
                                    style: .code, singleLine: false))
            }
            return blocks
        }
    }

    /// The text, and after a clipped one how much more there is.
    private static func clippedText(_ text: NSAttributedString, _ entry: ConversationEntry, _ style: TextStyle) -> NSAttributedString {
        guard let whole = entry.clipped else { return text }
        let more = ByteCountFormatter.string(fromByteCount: Int64(max(0, whole - entry.entry.text.utf8.count)), countStyle: .file)
        let out = NSMutableAttributedString(attributedString: text)
        out.append(style.text("\n… \(more) more", style.small, .secondaryLabelColor))
        return out
    }

    /// Inline markdown of an assistant's text: bold, italic, code, strikethrough and links. The lines stay as written.
    static func markdown(_ text: String, size: CGFloat) -> NSAttributedString {
        markdown(text, style: TextStyle(size: size))
    }

    private static func markdown(_ text: String, style: TextStyle) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return style.text(text, style.body) }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            var font = intent.contains(.code) ? style.mono : style.body
            if intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if intent.contains(.code) { attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.06) }
            if let link = run.link { attributes[.link] = link }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return out
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    /// The input of a tool call in a few words: the value that names what it acts on, else its first string.
    static func toolSummary(_ input: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return firstLine(input) }
        for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt", "cmd"] {
            if let value = object[key] as? String { return firstLine(value) }
            if let value = object[key] as? [String] { return firstLine(value.joined(separator: " ")) }
        }
        return object.keys.sorted().lazy.compactMap { object[$0] as? String }.first.map(firstLine) ?? firstLine(input)
    }

    /// A tool call's JSON input, indented; a clipped one, which does not parse, as it is.
    private static func pretty(_ input: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return input }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Layout

    /// Lays the blocks out for `width`, once for each width.
    func height(for width: CGFloat) -> CGFloat {
        if let laidOut {
            if laidOut.width == width { return laidOut.height }
            BodyCount.tick("ChatRow")
        }
        var frames: [NSRect] = []
        var y: CGFloat = 0
        for block in blocks {
            let inset = block.inset
            let maxText = max(1, (block.style.isBubble ? width * 0.8 : width) - 2 * inset.width)
            let font = block.text.length > 0 ? block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
            let measured = block.text.boundingRect(with: NSSize(width: maxText, height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading])
            let textHeight = block.singleLine || block.text.length == 0
                ? ceil(font.map { $0.ascender - $0.descender + $0.leading } ?? 16) : ceil(measured.height)
            let blockWidth = block.style.isBubble ? min(width, ceil(measured.width) + 2 * inset.width) : width
            let x = block.style.isBubble ? width - blockWidth : 0
            frames.append(NSRect(x: x, y: y, width: blockWidth, height: textHeight + 2 * inset.height))
            y += textHeight + 2 * inset.height + Self.blockGap
        }
        let height = max(0, y - Self.blockGap)
        laidOut = (width, frames, height)
        return height
    }

    override func draw(_ dirtyRect: NSRect) {
        _ = height(for: bounds.width)
        guard let frames = laidOut?.frames else { return }
        for (block, frame) in zip(blocks, frames) {
            let inset = block.inset
            let textRect = frame.insetBy(dx: inset.width, dy: inset.height)
            switch block.style {
            case .plain: break
            case .bubble:
                NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
            case .pendingBubble:
                NSColor.controlAccentColor.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).fill()
            case .code:
                NSColor.labelColor.withAlphaComponent(0.05).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            case .card:
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
                NSColor.labelColor.withAlphaComponent(0.04).setFill()
                path.fill()
                NSColor.separatorColor.setStroke()
                path.stroke()
            case .marker:
                // A thin line across the row, broken by the words in its middle.
                let words = ceil(block.text.size().width)
                let side = max(0, (frame.width - words) / 2 - 8), y = frame.midY.rounded(.down)
                NSColor.separatorColor.setFill()
                NSRect(x: 0, y: y, width: side, height: 1).fill()
                NSRect(x: frame.width - side, y: y, width: side, height: 1).fill()
                block.text.draw(with: NSRect(x: (frame.width - words) / 2, y: frame.minY, width: words, height: frame.height),
                                options: [.usesLineFragmentOrigin])
                continue
            }
            let options: NSString.DrawingOptions = block.singleLine ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : [.usesLineFragmentOrigin]
            block.text.draw(with: textRect, options: options)
        }
    }

    // MARK: Pressing

    override func mouseDown(with event: NSEvent) {
        // The list takes Focus first, as a click anywhere in it does.
        super.mouseDown(with: event)
        press?(item)
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { press == nil ? .staticText : .button }
    override func accessibilityIdentifier() -> String { item.id }
    override func accessibilityLabel() -> String? { blocks.map(\.text.string).joined(separator: "\n") }
    override func accessibilityValue() -> Any? {
        switch item.row {
        case .tool, .marker(_, .some): isOpen ? "open" : "closed"
        default: nil
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        press(item)
        return true
    }
}
