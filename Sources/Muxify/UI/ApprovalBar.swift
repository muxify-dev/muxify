import MuxifyCore
import SwiftUI

/// The bar over a Pane in its Terminal View whose Approval a Chat View holds elsewhere, on this Mac or on another client.
/// While the hook holds it, the terminal shows no dialog, so the bar says where the Approval is and gives it back with "Answer
/// here". It floats where Find in Pane does (ADR 0051), so the Panes keep their size.
struct ApprovalBar: View {
    let approval: Approval
    let answering: Bool
    let failure: String?
    let answerHere: () -> Void
    /// Hears where the bar is in `space`, so what else draws at the top of the Terminal stays clear of it.
    let onFrame: (CGRect) -> Void
    let space: String
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Approval open in the Chat View")
                    .font(fontSize.font(12, weight: .medium))
                    .accessibilityIdentifier("approval-bar-text")
                if let failure {
                    Text(failure)
                        .font(fontSize.font(11))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .accessibilityIdentifier("approval-bar-failure")
                }
            }
            Text("·").foregroundStyle(.secondary)
            Button("Answer here", action: answerHere)
                .disabled(answering)
                .accessibilityIdentifier("approval-bar-answer-here")
        }
        .font(fontSize.font(12))
        .controlSize(fontSize.systemControlSize)
        .help(approval.title)
        .padding(.horizontal, 10)
        .frame(minHeight: fontSize(34))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("approval-bar")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { onFrame($0) }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}
