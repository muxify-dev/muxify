import SwiftUI
import MuxifyCore

/// Keep the badge in a SwiftUI button-style Menu. macOS's borderless menu
/// extracts only its label's image/text and discards the capsule and colors.
///
/// While more than one Environment is shown, the badge is the status button of ADR 0141: its label counts the shown
/// Environments that are not live. Its menu lists every Environment with its show switch (ADR 0144), the Host state of
/// each shown one, and Try now.
struct EnvironmentSelector: View {
    let rows: [EnvironmentMenuRow]
    let activeEnvironment: RemoteEnvironment?
    let isConnected: Bool
    let hasConnectionError: Bool
    let status: String
    /// Every shown Environment with its Host state; nil while only one is shown.
    var shown: [CardEnvironment]? = nil
    var canTryAgain: (CardEnvironment) -> Bool = { _ in false }
    var onTryAgain: (CardEnvironment) -> Void = { _ in }
    var onRepair: (CardEnvironment) -> Void = { _ in }
    let onToggle: (String?) -> Void
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        Menu {
            ForEach(rows) { row in
                Toggle(isOn: Binding(get: { row.isShown }, set: { _ in onToggle(row.name) })) {
                    if let icon = row.icon { Label(row.title, systemImage: icon) } else { Text(row.title) }
                }
                .disabled(!row.canToggle)
                if let environment = row.cardEnvironment, canTryAgain(environment) {
                    if let repair = environment.state.repair {
                        Button(repair.rawValue) { onRepair(environment) }
                            .accessibilityLabel("\(repair.rawValue), \(environment.name)")
                    }
                    Button("Try now") { onTryAgain(environment) }
                        .accessibilityLabel("Try now, \(environment.name)")
                }
            }
        } label: {
            if let shown {
                EnvironmentStatusLabel(shown: shown)
            } else {
                EnvironmentBadgeLabel(name: activeEnvironment?.name ?? "Local", isRemote: activeEnvironment != nil,
                                      isConnected: isConnected, hasConnectionError: hasConnectionError)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The badge's whole name up to the maximum; cut only when the header has no other room left.
        .widthUpTo(fontSize(200))
        .accessibilityLabel("Environment")
        .accessibilityValue(shown.map(EnvironmentStatusLabel.spoken) ?? (activeEnvironment == nil ? "Local" : status))
        .help(shown.map(EnvironmentStatusLabel.spoken) ?? status)
    }
}

/// A row of the Environment menu: an Environment of the Config, with its show switch (ADR 0144).
struct EnvironmentMenuRow: Identifiable, Equatable {
    /// Nil for Local.
    let name: String?
    /// Its Host state while it is shown; nil while it is hidden.
    let state: HostState?
    /// False for the last shown Environment, which stays shown.
    let canToggle: Bool

    var id: String { name.map { "remote:" + $0 } ?? "local" }
    var isShown: Bool { state != nil }
    var shownName: String { name ?? CardEnvironment.localName }
    var title: String { shownName + ": " + (state?.words(of: shownName) ?? "Hidden") }

    /// ⚠ for a state that warns, a clock while it connects.
    var icon: String? {
        guard let state else { return nil }
        if state.isWarning { return "exclamationmark.triangle" }
        if case .connecting = state { return "clock" }
        return nil
    }

    /// The Environment as its cards name it, while it is shown.
    var cardEnvironment: CardEnvironment? {
        state.map { CardEnvironment(name: shownName, isLocal: name == nil, state: $0) }
    }
}
