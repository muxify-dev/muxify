import SwiftUI
import MuxifyCore

/// The Chat View in the Terminal's place: the Status line of the Agent above the list of its Entries, or, in a sub-agent's
/// chat, the way back to the parent's; in an empty list's place, what the Agent has not done yet or the end of it.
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-view")
    }
}
