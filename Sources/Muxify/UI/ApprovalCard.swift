import SwiftUI
import MuxifyCore

/// An open Approval of the Pane's Agent, as the last row of the Chat View: what the Agent asks, and one button for each option
/// that its Chat Adapter gave. An option that `confirm`s takes a second tap, and one that `takesText` opens a field in the
/// card, whose text goes with the answer. The terminal dialog stays live: the first answer wins.
struct ApprovalCard: View {
    let approval: Approval
    let answering: Bool
    let failure: String?
    /// The text of the option that takes text. The Chat View keeps it, so it stays while the card redraws.
    @Binding var text: String
    let answer: (Approval.Option, String?) -> Void

    @Environment(\.interfaceFontSize) private var fontSize
    /// The option that waits for its second tap.
    @State private var confirming: String?
    /// The option whose text field is open.
    @State private var writing: String?
    @FocusState private var fieldHasFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let thread = approval.thread {
                Text("Sub-agent · \(thread.title.isEmpty ? thread.kind.displayName : thread.title)")
                    .font(fontSize.font(11))
                    .foregroundStyle(.secondary)
            }
            Text(approval.title)
                .font(fontSize.font(13, weight: .semibold))
                .textSelection(.enabled)
                .accessibilityIdentifier("approval-title")
            if !approval.body.isEmpty {
                ScrollView {
                    Text(approval.body)
                        .font(.system(size: fontSize(12), design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: fontSize(120))
                .fixedSize(horizontal: false, vertical: true)
            }
            if let option = approval.options.first(where: { $0.id == writing }) {
                field(for: option)
            } else {
                buttons
            }
            if let failure {
                Text(failure)
                    .font(fontSize.font(11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .accessibilityIdentifier("approval-failure")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.6)))
        .disabled(answering)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("approval-card")
        .onChange(of: approval.id) {
            confirming = nil
            writing = nil
            text = ""
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            ForEach(approval.options, id: \.id) { option in
                let confirms = confirming == option.id
                Button(confirms ? "Confirm \(option.label.trimmingCharacters(in: CharacterSet(charactersIn: "…")))" : option.label) {
                    pick(option)
                }
                .buttonStyle(.bordered)
                .tint(option.style == .destructive ? .red : option.style == .primary ? .accentColor : nil)
                .accessibilityIdentifier(confirms ? "approval-confirm-\(option.id)" : "approval-option-\(option.id)")
            }
        }
    }

    private func field(for option: Approval.Option) -> some View {
        HStack(spacing: 8) {
            TextField("Tell the Agent why (optional)", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($fieldHasFocus)
                .onSubmit { answer(option, text) }
                .accessibilityIdentifier("approval-text")
            Button(option.label.trimmingCharacters(in: CharacterSet(charactersIn: "…"))) { answer(option, text) }
                .tint(option.style == .destructive ? .red : nil)
                .accessibilityIdentifier("approval-text-send")
            Button("Cancel") {
                writing = nil
                text = ""
            }
            .accessibilityIdentifier("approval-text-cancel")
        }
        // The field appears in place of the buttons: it takes Focus once it is in the window.
        .task { fieldHasFocus = true }
    }

    private func pick(_ option: Approval.Option) {
        if option.takesText {
            confirming = nil
            writing = option.id
        } else if option.confirm, confirming != option.id {
            confirming = option.id
        } else {
            confirming = nil
            answer(option, nil)
        }
    }
}
