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
    /// The labels picked so far, for questions that wait for "Send answers".
    @State private var picks: QuestionPicks
    /// The plan's text, made once for the Approval: each redraw of the Chat View makes the card again, and each made the
    /// plan's lines again.
    @State private var planText = PlanText.Memo()
    @FocusState private var fieldHasFocus: Bool

    init(approval: Approval, answering: Bool, failure: String?, text: Binding<String>, answer: @escaping (Pick) -> Void) {
        self.approval = approval
        self.answering = answering
        self.failure = failure
        _text = text
        self.answer = answer
        _picks = State(initialValue: QuestionPicks(questions: approval.questions))
    }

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
            if approval.kind == .plan, case .rows(let rows) = planText.text(for: approval) {
                // A long plan lays out only the rows in view: a whole 50 KB Text in the card took about 0.5 s to draw.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows.indices, id: \.self) { at in
                            Text(PlanText.styled(rows[at])).font(fontSize.font(12)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .textSelection(.enabled)
                    .accessibilityIdentifier("approval-body")
                }
                .frame(height: fontSize(320))
            } else if !approval.body.isEmpty {
                ScrollView {
                    bodyText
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
                effects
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
            picks = QuestionPicks(questions: approval.questions)
            text = ""
        }
    }

    /// A plan shows with its inline styles and its own line breaks. A tool's input stays monospaced.
    private var bodyText: Text {
        guard approval.kind == .plan else { return Text(approval.body).font(.system(size: fontSize(12), design: .monospaced)) }
        guard case .whole(let styled) = planText.text(for: approval) else { return Text("") }
        return Text(styled).font(fontSize.font(12))
    }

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
            if !picks.answersAtOnce {
                Button("Send answers") { answer(.answers(picks.picked)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!picks.complete)
                    .accessibilityIdentifier("approval-send-answers")
            }
        }
    }

    private func pickButtons(_ question: Approval.Question) -> some View {
        ForEach(question.options, id: \.id) { option in
            let picked = picks.isPicked(option.id, of: question.id)
            Button {
                if let answers = picks.tap(option.id, of: question) { answer(.answers(answers)) }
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

    /// What an option changes past this answer, such as the settings that "Always allow…" writes, under the buttons, so the
    /// user reads it before the tap.
    private var effects: some View {
        ForEach(approval.options.filter { !$0.effects.isEmpty }, id: \.id) { option in
            let heading = option.label.trimmingCharacters(in: CharacterSet(charactersIn: "…")) + ":"
            // Rules, modes and folders come as code spans.
            let lines = option.effects.map { (try? AttributedString(markdown: "· " + $0)) ?? AttributedString("· " + $0) }
            VStack(alignment: .leading, spacing: 2) {
                Text(heading)
                ForEach(lines.indices, id: \.self) { at in Text(lines[at]) }
            }
            .font(fontSize.font(11))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([heading] + lines.map { String($0.characters) }).joined(separator: "\n"))
            .accessibilityIdentifier("approval-effects-\(option.id)")
        }
    }

    private func field(for option: Approval.Option) -> some View {
        let sends = Self.sends(text, in: approval)
        return HStack(spacing: 8) {
            TextField(approval.kind == .plan ? "What should change?" : "Tell the Agent why (optional)", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($fieldHasFocus)
                .onSubmit { if sends { answer(.option(option, text: text)) } }
                .accessibilityIdentifier("approval-text")
            Button(option.label.trimmingCharacters(in: CharacterSet(charactersIn: "…"))) { answer(.option(option, text: text)) }
                .tint(option.style == .destructive ? .red : nil)
                .disabled(!sends)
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

    /// Whether the field's text can go: "Change the plan…" asks the model for a change, so it needs words, and the Claude
    /// Code Adapter refuses it without them. "Deny…" sends its default reason.
    static func sends(_ text: String, in approval: Approval) -> Bool {
        approval.kind != .plan || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

/// The labels picked on a question card, by question id. One question that takes one label answers at its first tap.
/// Several questions, or one that takes more labels, wait for "Send answers" until each question has its label.
struct QuestionPicks: Equatable {
    let questions: [Approval.Question]
    private(set) var picked: [String: [String]] = [:]

    var answersAtOnce: Bool { questions.count == 1 && !questions[0].multi }

    /// Each question has a label, so "Send answers" is on.
    var complete: Bool { questions.allSatisfy { !(picked[$0.id] ?? []).isEmpty } }

    func isPicked(_ option: String, of question: String) -> Bool { picked[question]?.contains(option) == true }

    /// A tap on a label: it answers at once, and gives the answers to send, or it picks the label, or unpicks it. A question
    /// that takes one label swaps its pick.
    mutating func tap(_ option: String, of question: Approval.Question) -> [String: [String]]? {
        if answersAtOnce { return [question.id: [option]] }
        var labels = picked[question.id] ?? []
        if let at = labels.firstIndex(of: option) {
            labels.remove(at: at)
        } else {
            labels = question.multi ? labels + [option] : [option]
        }
        picked[question.id] = labels
        return nil
    }
}

/// A plan's text, made once for its Approval. Each line is styled as inline markdown by itself, in a short plan and in a
/// long one, so the two show the same: a style that spans a line break shows its marks in both. A long plan comes as rows
/// that a lazy list lays out and styles only in view, since a whole 50 KB plan as one Text took about 0.5 s to lay out and
/// styling it all at once added about 25 ms to the card's first frame. A line longer than `rowLength` is cut into rows,
/// at its last space before the limit when it has one: one 50 KB line as one Text took about 0.3 s. A style that spans
/// such a cut shows its marks.
enum PlanText: Equatable {
    case whole(AttributedString)
    case rows([Substring])

    /// A plan longer than this, in UTF-8 bytes, shows as rows in a box of fixed height.
    static let longBytes = 4096
    /// The most characters in one row of a long plan.
    static let rowLength = 1000

    init(_ plan: String) {
        let lines = plan.split(separator: "\n", omittingEmptySubsequences: false)
        guard plan.utf8.count > Self.longBytes else {
            var whole = AttributedString()
            for (at, line) in lines.enumerated() {
                if at > 0 { whole.append(AttributedString("\n")) }
                whole.append(Self.styled(line))
            }
            self = .whole(whole)
            return
        }
        self = .rows(lines.flatMap(Self.rows))
    }

    static func styled(_ line: Substring) -> AttributedString {
        (try? AttributedString(markdown: String(line), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(line)
    }

    /// A line in rows of at most `rowLength` characters, each cut after its last space when it has one.
    private static func rows(_ line: Substring) -> [Substring] {
        var rows: [Substring] = [], rest = line
        while let limit = rest.index(rest.startIndex, offsetBy: rowLength, limitedBy: rest.endIndex), limit < rest.endIndex {
            let end = rest[..<limit].lastIndex(of: " ").map(rest.index(after:)) ?? limit
            rows.append(rest[..<end])
            rest = rest[end...]
        }
        return rows + [rest]
    }

    /// The styled text of one Approval's plan, kept while the card shows that Approval.
    final class Memo {
        private var made: (id: String, text: PlanText)?

        func text(for approval: Approval) -> PlanText {
            if let made, made.id == approval.id { return made.text }
            let text = PlanText(approval.body)
            made = (approval.id, text)
            return text
        }
    }
}
