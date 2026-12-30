import MuxifyCore
import SwiftUI

/// A Session of another shown Environment in Sessions mode (ADR 0143): its name, its Host's name and its Windows'
/// count, closed. It is dimmed while its Environment is not live, with Try now in its menu. A press or its card key
/// goes to the Session in this App Window (ADR 0142).
struct EnvironmentSessionView: View {
    let store: WorkspaceStore
    let session: EnvironmentSession
    /// The coordinate space of the list's scroll view.
    let viewport: String

    private var summary: String {
        session.windowCount == 1 ? "1 Window" : "\(session.windowCount) Windows"
    }

    var body: some View {
        SidebarCard(isOpen: false, holdsSelection: false, mark: nil, viewport: viewport,
                    restingOpacity: session.environment.state.isLive ? 1 : 0.55, identifier: session.id,
                    handle: CardHandle(onTap: press)) {
            CardHeader(title: session.name, isOpen: false, mark: nil, hintTarget: .environmentSession(session.id),
                       summary: summary, environment: session.environment) {
                if session.hasBell { BellMark() }
            }
            .modifier(CardHandle(onTap: press))
            .accessibilityAction(.default, press)
            .accessibilityIdentifier(session.id)
        } content: {
            EmptyView()
        } menu: {
            Button("Go to Session", action: press)
            if store.canTryAgain(session.environment) {
                Button("Try now") { store.tryAgain(session.environment) }
            }
        }
    }

    private func press() {
        store.go(to: session)
    }
}
