import MuxifyCore
import SwiftUI

/// A card of another shown Environment on the one Board (ADR 0141): its title, its Host's name and its mark, closed.
/// It is dimmed while its Environment is not live, with Try now in its menu. A press or its card key goes to the card
/// in this App Window (ADR 0142). A drag puts it among the cards of every Environment when its Host sends keys.
struct EnvironmentCardView: View {
    let store: WorkspaceStore
    let card: BoardModel.EnvironmentCard
    let drag: ListDrag<BoardDragID>
    /// The cards that the drag can reach, as the stack shows them now.
    let order: [StackSlot<BoardDragID>]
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
        if card.isKeyed {
            view.listDragItem(.environmentCard(card.id), drag: drag, shown: order, cornerRadius: 9)
        } else {
            view.listDragFixed(card.id, drag: drag, shown: order)
        }
    }

    private var view: some View {
        SidebarCard(isOpen: false, holdsSelection: false, mark: card.mark, viewport: TopicCard.viewport,
                    restingOpacity: idleLabel == nil && card.environment.state.isLive ? 1 : 0.55, identifier: card.id, handle: handle) {
            CardHeader(title: card.title, isOpen: false, mark: card.mark, isPinned: card.isPinned,
                       hintTarget: .environmentCard(card.id), notes: (card.isPinned ? ["Pinned"] : []) + (idleLabel.map { [$0] } ?? []), summary: summary, note: card.note,
                       environment: card.environment) {
                if let idleLabel { Text(idleLabel).font(fontSize.font(10)).foregroundStyle(.secondary) }
            }
            .modifier(handle)
            .accessibilityAction(.default, press)
            .accessibilityIdentifier(card.id)
        } content: {
            EmptyView()
        } menu: {
            Button("Go to Topic", action: press)
            if store.canTryAgain(card.environment) {
                Button("Try now") { store.tryAgain(card.environment) }
            }
            let steps = store.board.steps(of: card)
            Button("Move Up") { store.moveCard(card, .up) }.disabled(!steps.canMove(.up))
            Button("Move Down") { store.moveCard(card, .down) }.disabled(!steps.canMove(.down))
        }
    }

    private var handle: CardHandle {
        CardHandle(drag: drag, id: .environmentCard(card.id), isEnabled: card.isKeyed && !store.changingTopic, onTap: press) { drop in
            store.drop(.environmentCard(card.id), at: drop)
        }
    }

    private func press() {
        store.go(to: card)
    }
}
