import SwiftUI
import MuxifyCore

/// An open Approval of the Pane's Agent, as the last row of the Chat View: what the Agent asks, and one button for each option
/// that its Chat Adapter gave. An option that `confirm`s takes a second tap, and one that `takesText` opens a field in the
/// card, whose text goes with the answer. A question shows its questions with a button for each label, and a plan its text.
/// The terminal dialog stays live: the first answer wins.
struct ApprovalCard: View {
    /// What the user answered: an option of the Approval, or a label for each of its questions.
    enum Pick {
        case option(Approval.Option, text: String?)
        case answers([String: [String]])
    }

    let approval: Approval
    let answering: Bool
    let failure: String?
    /// The text of the option that takes text. The Chat View keeps it, so it stays while the card redraws.
    @Binding var text: String
    let answer: (Pick) -> Void

    @Environment(\.interfaceFontSize) private var fontSize
    /// The option that waits for its second tap.
    @State private var confirming: String?
    /// The option whose text field is open.
    @State private var writing: String?
    /// The labels picked so far, by question id, for a question that waits for "Send answers".
    @State private var picks: [String: [String]] = [:]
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
            if approval.kind == .plan, let lines = longPlanLines {
                // A long plan lays out only the lines in view: a whole 50 KB Text in the card took about 0.5 s to draw.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { at in
                            body(lines[at]).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .textSelection(.enabled)
                    .accessibilityIdentifier("approval-body")
                }
                .frame(height: fontSize(320))
            } else if !approval.body.isEmpty {
                ScrollView {
                    body(approval.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("approval-body")
                }
                .frame(maxHeight: fontSize(approval.kind == .plan ? 320 : 120))
                .fixedSize(horizontal: false, vertical: true)
            }
            if !approval.questions.isEmpty {
                questions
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
            picks = [:]
            text = ""
        }
    }

    /// The lines of a plan too long to show whole in the card, nil for a shorter plan, which takes only the room it needs.
    private var longPlanLines: [String]? {
        guard approval.body.utf8.count > 4096 else { return nil }
        return approval.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// A plan is markdown, so it shows with its inline styles and its own line breaks. A tool's input stays monospaced.
    private func body(_ text: String) -> Text {
        guard approval.kind == .plan else { return Text(text).font(.system(size: fontSize(12), design: .monospaced)) }
        let styled = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        return Text(styled).font(fontSize.font(12))
    }

    /// One question that takes one label answers at its first tap. Several questions, or one that takes more labels, wait
    /// for "Send answers" until each question has its label.
    private var answersAtOnce: Bool { approval.questions.count == 1 && approval.questions[0].multi == false }

    private var questions: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(approval.questions, id: \.id) { question in
                VStack(alignment: .leading, spacing: 6) {
                    Text(question.text + (question.multi ? " (pick any)" : ""))
                        .font(fontSize.font(12, weight: .medium))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("approval-question-\(question.id)")
                    // A row of labels, or a column when the row is wider than the card.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { pickButtons(question) }
                        VStack(alignment: .leading, spacing: 6) { pickButtons(question) }
                    }
                }
            }
            if !answersAtOnce {
                Button("Send answers") { answer(.answers(picks)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(approval.questions.contains { picks[$0.id]?.isEmpty ?? true })
                    .accessibilityIdentifier("approval-send-answers")
            }
        }
    }

    private func pickButtons(_ question: Approval.Question) -> some View {
        ForEach(question.options, id: \.id) { option in
            let picked = picks[question.id]?.contains(option.id) == true
            Button {
                pick(option, of: question)
            } label: {
                Label(option.label, systemImage: "checkmark")
                    .labelStyle(PickLabelStyle(picked: picked))
            }
            .buttonStyle(.bordered)
            .tint(picked ? .accentColor : nil)
            .accessibilityIdentifier("approval-pick-\(question.id)-\(option.id)")
            .accessibilityValue(picked ? "on" : "off")
        }
    }

    private func pick(_ option: Approval.Option, of question: Approval.Question) {
        if answersAtOnce { return answer(.answers([question.id: [option.id]])) }
        var picked = picks[question.id] ?? []
        if let at = picked.firstIndex(of: option.id) {
            picked.remove(at: at)
        } else {
            picked = question.multi ? picked + [option.id] : [option.id]
        }
        picks[question.id] = picked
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
            TextField(approval.kind == .plan ? "What should change?" : "Tell the Agent why (optional)", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($fieldHasFocus)
                .onSubmit { answer(.option(option, text: text)) }
                .accessibilityIdentifier("approval-text")
            Button(option.label.trimmingCharacters(in: CharacterSet(charactersIn: "…"))) { answer(.option(option, text: text)) }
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
            answer(.option(option, text: nil))
        }
    }
}

/// A label's mark shows only while it is picked, so an unpicked label takes no room for it.
private struct PickLabelStyle: LabelStyle {
    let picked: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if picked { configuration.icon }
            configuration.title
        }
    }
}
