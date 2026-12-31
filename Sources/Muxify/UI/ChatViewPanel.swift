import SwiftUI
import MuxifyCore

/// The Chat View in its Pane's place: the Status line of the Agent above the list of its Entries, or, in a sub-agent's
/// chat, the way back to the parent's; in an empty list's place, what the Agent has not done yet or the end of it; under the
/// list, the cards of the open Approvals, then the input that sends the user's text to the Agent.
struct ChatViewPanel: View {
    let chatView: ChatView
    /// How much of it stays visible. The cards of the Approvals do not fade.
    var opacity = AppearanceOpacity.full
    @Environment(\.interfaceFontSize) private var fontSize
    /// The Pane's height.
    @State private var height: CGFloat = 0
    /// The popover of the running sub-agents is open.
    @State private var listsSubagents = false

    /// A plan's box takes 40% of the Pane and scrolls inside: a fixed box hid all of a short Pane.
    private var planHeight: CGFloat { height > 0 ? height * 0.4 : fontSize(320) }

    var body: some View {
        let rows = chatView.statusRows
        let active = chatView.active
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if let thread = chatView.thread {
                    HStack(spacing: 8) {
                        Button(action: chatView.back) {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .buttonStyle(.borderless)
                        .help("Back to the parent's chat (⎋)")
                        .accessibilityIdentifier("chat-thread-back")
                        Text("Sub-agent · \(thread.title.isEmpty ? thread.kind.displayName : thread.title)")
                            .font(fontSize.font(12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .accessibilityIdentifier("chat-thread-title")
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: fontSize(28))
                    Divider()
                } else if chatView.head?.agent != nil {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        if let status = chatView.statusLine(at: .now, active: active) {
                            statusLine(status, active: active, rows: rows)
                        }
                    }
                    Divider()
                }
            }
            .chatFade(opacity)
            ListAndCards {
                ZStack {
                    ChatListView(chatView: chatView, entries: chatView.entries, markers: chatView.markers, turns: chatView.turns,
                                 subagents: chatView.subagents, pending: chatView.pendingRows,
                                 anchorKey: chatView.anchorKey,
                                 fontSize: fontSize(13))
                    if let empty = chatView.emptyState {
                        Text(empty)
                            .font(fontSize.font(13))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("chat-empty")
                    }
                }
                .chatFade(opacity)
                if !chatView.approvals.isEmpty {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(chatView.approvals, id: \.id) { approval in
                                ApprovalCard(approval: approval, answering: chatView.answering.contains(approval.id),
                                             failure: chatView.answerFailures[approval.id], planHeight: planHeight,
                                             text: Binding { chatView.approvalTexts[approval.id] ?? "" } set: { chatView.approvalTexts[approval.id] = $0 }) { pick in
                                    chatView.answer(approval, pick)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    }
                    .accessibilityIdentifier("approval-cards")
                }
            }
            VStack(spacing: 0) {
                if let hint = chatView.slowStartHint {
                    Divider()
                    slowStart(hint)
                }
                Divider()
                input
            }
            .chatFade(opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
        .onChange(of: active.isEmpty && rows.isEmpty) { _, none in if none { listsSubagents = false } }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-view")
    }

    /// The Status line. With sub-agents, shells or Monitors running it is a button, and its popover lists them, a nested
    /// sub-agent under its parent and a task under its owner: a pick opens that sub-agent's chat, as a click on its row does.
    @ViewBuilder
    private func statusLine(_ status: String, active: ChatSubagents.Active, rows: [ChatSubagents.Row]) -> some View {
        let text = Text(status)
            .font(fontSize.font(12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: fontSize(26))
        if active.isEmpty && rows.isEmpty {
            text.accessibilityIdentifier("chat-status")
        } else {
            Button { listsSubagents.toggle() } label: { text.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(status)
                .accessibilityIdentifier("chat-status")
                .popover(isPresented: $listsSubagents, arrowEdge: .bottom) { subagentList(rows) }
        }
    }

    /// A parent that does not run shows dimmed, for the place of the running ones under it.
    private func subagentList(_ rows: [ChatSubagents.Row]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows) { row in
                switch row {
                case .subagent(let listed): subagentRow(listed)
                case .task(let task, let depth): taskRow(task, depth: depth)
                }
            }
        }
        .padding(6)
        .frame(width: fontSize(320))
    }

    /// A background shell or Monitor under its owner. It opens nothing.
    private func taskRow(_ task: MuxifyCore.BackgroundTask, depth: Int) -> some View {
        Text(ChatSubagents.words(task))
            .font(fontSize.font(12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10 + fontSize(14) * CGFloat(depth))
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat-task-\(task.id)")
    }

    private func subagentRow(_ listed: ChatSubagents.Listed) -> some View {
        let subagent = listed.subagent
        return Button {
            listsSubagents = false
            if let ref = chatView.threadRef(of: subagent) { chatView.open(ref) }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(subagent.title.isEmpty ? subagent.name : "\(subagent.name) · \(subagent.title)")
                    .font(fontSize.font(12, weight: .medium))
                    .foregroundStyle(subagent.running ? .primary : .secondary)
                if let now = listed.nowUsing {
                    Text(now).font(fontSize.font(11)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10 + fontSize(14) * CGFloat(listed.depth))
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat-subagent-\(subagent.thread)")
    }

    /// An Agent that takes long to start can wait for an answer in its terminal, which only the Terminal View shows.
    private func slowStart(_ hint: String) -> some View {
        HStack(spacing: 12) {
            Text(hint)
                .font(fontSize.font(12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("chat-start-hint")
            Button("Show terminal") { chatView.showTerminal?() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("chat-show-terminal")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var input: some View {
        let block = chatView.sendBlock
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    ChatInputView(chatView: chatView, text: chatView.draft, fontSize: fontSize(13))
                    if chatView.draft.isEmpty {
                        Text(chatView.inputPrompt)
                            .font(fontSize.font(13))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                Button("Send", action: chatView.send)
                    .controlSize(.large)
                    .disabled(!chatView.canSend)
                    .help(block?.reason ?? "Send to the Agent (↩). ⇧↩ makes a new line.")
                    .accessibilityIdentifier("chat-send")
            }
            if let block, block == .approvalInTerminal {
                Button(block.reason) { chatView.showTerminal?() }
                    .buttonStyle(.link)
                    .font(fontSize.font(11))
                    .accessibilityIdentifier("chat-answer-in-terminal")
            } else if let block {
                Text(block.reason)
                    .font(fontSize.font(11))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat-send-blocked")
            } else if let failure = chatView.sendFailure {
                Text(failure)
                    .font(fontSize.font(11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .accessibilityIdentifier("chat-send-failure")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// The list over the cards of the open Approvals. The cards take their own height up to 60% of the place, and scroll inside
/// when they need more; the list takes the rest, so a long plan and a second card in a short Pane leave it a height.
private struct ListAndCards: Layout {
    static let cardsShare: CGFloat = 0.6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let list = subviews.first else { return }
        var cardsHeight: CGFloat = 0
        if subviews.count > 1 {
            let cards = subviews[1]
            cardsHeight = min(cards.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height, bounds.height * Self.cardsShare)
            cards.place(at: CGPoint(x: bounds.minX, y: bounds.maxY - cardsHeight), proposal: ProposedViewSize(width: bounds.width, height: cardsHeight))
        }
        list.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height - cardsHeight))
    }
}

/// The Pane fade over a part of a Chat View.
private struct ChatFade: NSViewRepresentable {
    let opacity: AppearanceOpacity

    func makeNSView(context: Context) -> PaneFade { PaneFade(frame: .zero) }

    func updateNSView(_ fade: PaneFade, context: Context) { fade.show(opacity, over: .windowBackgroundColor) }
}

private extension View {
    func chatFade(_ opacity: AppearanceOpacity) -> some View {
        overlay { ChatFade(opacity: opacity).allowsHitTesting(false).accessibilityHidden(true) }
    }
}
