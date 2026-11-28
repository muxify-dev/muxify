import SwiftUI
import MuxifyCore

/// The Chat View in the Terminal's place: the Status line of the Agent above the list of its Entries, and, in an empty list's
/// place, what the Agent has not done yet or the end of it.
struct ChatViewPanel: View {
    let chatView: ChatView
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        VStack(spacing: 0) {
            if let status = chatView.statusLine {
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
                ChatListView(chatView: chatView, entries: chatView.entries, paneID: chatView.paneID, fontSize: fontSize(13))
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
