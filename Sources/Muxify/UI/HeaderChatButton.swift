import SwiftUI
import MuxifyCore

/// Switches the active Pane between its Chat View and its Terminal View. It shows only for a Pane that has both: an Agent
/// that the Environment can read the conversation of (ADR 0111, ADR 0115).
struct HeaderChatButton: View {
    let store: WorkspaceStore
    let help: (String) -> String

    var body: some View {
        if store.chatOfferedPane != nil {
            let isOn = store.activeChatPane != nil
            TitlebarButton(systemName: "text.bubble", help: help(isOn ? "Show Terminal View" : "Show Chat View"), isOn: isOn,
                           action: store.toggleChatView)
                .accessibilityIdentifier("toggle-chat-view")
                .accessibilityLabel(isOn ? "Show Terminal View" : "Show Chat View")
                .padding(.trailing, 4)
                .layoutPriority(2)
        }
    }
}
