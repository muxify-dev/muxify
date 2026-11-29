import SwiftUI
import MuxifyCore

/// The Chat View in the Terminal's place: the Status line of the Agent above the list of its Entries, or, in a sub-agent's
/// chat, the way back to the parent's; in an empty list's place, what the Agent has not done yet or the end of it; under the
/// list, the cards of the open Approvals, then the input that sends the user's text to the Agent.
struct ChatViewPanel: View {
    let chatView: ChatView
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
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
            } else if let status = chatView.statusLine {
                Text(status)
                    .font(fontSize.font(12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .frame(height: fontSize(26))
                    .accessibilityIdentifier("chat-status")
                Divider()
            }
            ZStack {
                ChatListView(chatView: chatView, entries: chatView.entries, markers: chatView.markers, anchorKey: chatView.anchorKey,
                             fontSize: fontSize(13))
                if let empty = chatView.emptyState {
                    Text(empty)
                        .font(fontSize.font(13))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("chat-empty")
                }
            }
            if !chatView.approvals.isEmpty {
                VStack(spacing: 8) {
                    ForEach(chatView.approvals, id: \.id) { approval in
                        ApprovalCard(approval: approval, answering: chatView.answering.contains(approval.id),
                                     failure: chatView.answerFailures[approval.id],
                                     text: Binding { chatView.approvalTexts[approval.id] ?? "" } set: { chatView.approvalTexts[approval.id] = $0 }) { option, text in
                            chatView.answer(approval, option: option, text: text)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            Divider()
            input
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-view")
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
            if let block {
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
