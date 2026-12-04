import SwiftUI
import MuxifyCore

/// The choice that a Dormant or Settled Topic, or a Dormant Board Session, shows in place of the terminal: Reopen or
/// Start Fresh, each with the Sessions it will create.
struct ReopenChoiceView: View {
    let store: WorkspaceStore
    let reopen: [TopicReopening.Session]
    let startFresh: [TopicReopening.Session]
    let choose: (TopicReopening.Choice) -> Void
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                column(.reopen, reopen, title: "Reopen", summary: "The remembered Windows, Panes, Tabs and Agents.")
                column(.startFresh, startFresh, title: "Start Fresh", summary: "One shell Window in each remembered Session.")
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Start Fresh") { choose(.startFresh) }
                    .accessibilityIdentifier("reopen-choice-start-fresh")
                Button("Reopen") { choose(.reopen) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("reopen-choice-reopen")
            }
            .disabled(store.changingTopic)
            .controlSize(fontSize.systemControlSize)
        }
        .font(fontSize.font(.body))
        // A maximum, so in a narrower Terminal the choice takes the width there is.
        .frame(maxWidth: fontSize(760))
    }

    private func column(_ choice: TopicReopening.Choice, _ sessions: [TopicReopening.Session], title: String, summary: String) -> some View {
        let id = choice == .reopen ? "reopen" : "start-fresh"
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(fontSize.font(.headline))
            Text(summary).font(fontSize.font(.callout)).foregroundStyle(.secondary)
            ForEach(sessions, id: \.name) { session in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(session.baseName).fontWeight(.semibold)
                        if let branch = session.branch {
                            Text(branch).font(fontSize.font(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    Text((session.directory as NSString).abbreviatingWithTildeInPath)
                        .font(fontSize.font(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    if let worktree = session.remade {
                        Text(Self.warning(for: worktree)).font(fontSize.font(.caption)).foregroundStyle(.orange)
                    }
                    ForEach(Array(session.windows.enumerated()), id: \.offset) { _, window in
                        windowLine(window, in: session)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(id)-session-\(session.baseName)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    /// What the page says before the click, which is the consent: the branch and folder of the Worktree it makes again,
    /// and the folder it left when another checkout had it.
    static func warning(for worktree: TopicPlan.RemadeWorktree) -> String {
        func shown(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
        let moved = worktree.movedFrom.map { ", because another checkout has \(shown($0))" } ?? ""
        return "Makes the Worktree again: checks out \(worktree.spec.branch) at \(shown(worktree.spec.path))" + moved
    }

    private func windowLine(_ window: TopicReopening.Window, in session: TopicReopening.Session) -> some View {
        let tabs = window.browser.tabURLs.count
        let agents = window.agents.map(\.kind.displayName)
        let details = [Folder.local(window.directory) == Folder.local(session.directory) ? nil : (window.directory as NSString).abbreviatingWithTildeInPath,
                       window.panes.count == 1 ? nil : "\(window.panes.count) Panes",
                       tabs == 0 ? nil : tabs == 1 ? "1 Tab" : "\(tabs) Tabs",
                       agents.isEmpty ? nil : "resumes " + agents.joined(separator: ", ")].compactMap { $0 }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: agents.isEmpty ? "terminal" : "sparkles").foregroundStyle(.tertiary)
            Text(window.name)
            Text(details.joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .font(fontSize.font(.callout))
    }
}
