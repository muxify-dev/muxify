import MuxifyCore
import SwiftUI

/// A card of another shown Environment on the one Board (ADR 0141): its title, its Host's name and its mark, closed.
/// It is dimmed while its Environment is not live, with Try Again in its menu. Until the Location can be on another
/// Environment, a press opens or focuses that Environment's App Window.
struct EnvironmentCardView: View {
    let store: WorkspaceStore
    let card: BoardModel.EnvironmentCard
    @Environment(\.interfaceFontSize) private var fontSize

    private var idleLabel: String? {
        switch card.state {
        case .dormant: "Dormant"
        case .empty: "Empty"
        case .live: nil
        }
    }

    private var summary: String {
        card.windowCount == 0 ? "" : card.windowCount == 1 ? "1 Window" : "\(card.windowCount) Windows"
    }

    var body: some View {
        SidebarCard(isOpen: false, holdsSelection: false, mark: card.mark, viewport: TopicCard.viewport,
                    restingOpacity: idleLabel == nil && card.environment.state.isLive ? 1 : 0.55, identifier: card.id) {
            CardHeader(title: card.title, isOpen: false, mark: card.mark, isPinned: card.isPinned,
                       notes: (card.isPinned ? ["Pinned"] : []) + (idleLabel.map { [$0] } ?? []), summary: summary, note: card.note,
                       environment: card.environment) {
                if let idleLabel { Text(idleLabel).font(fontSize.font(10)).foregroundStyle(.secondary) }
            }
            .onTapGesture(perform: press)
            .accessibilityAction(.default, press)
            .accessibilityIdentifier(card.id)
        } content: {
            EmptyView()
        } menu: {
            Button("Go to Topic", action: press)
            if store.canTryAgain(card.environment) {
                Button("Try Again") { store.tryAgain(card.environment) }
            }
            let steps = store.board.steps(of: card)
            Button("Move Up") { store.moveCard(card, .up) }.disabled(!steps.canMove(.up))
            Button("Move Down") { store.moveCard(card, .down) }.disabled(!steps.canMove(.down))
        }
    }

    private func press() {
        store.selectEnvironment(named: card.environment.isLocal ? nil : card.environment.name)
    }
}
