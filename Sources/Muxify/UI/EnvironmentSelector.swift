import SwiftUI
import MuxifyCore

/// Keep the badge in a SwiftUI button-style Menu. macOS's borderless menu
/// extracts only its label's image/text and discards the capsule and colors.
///
/// While more than one Environment is shown, the badge is the status button of ADR 0141: its label counts the shown
/// Environments that are not live, and its menu lists each with its Host state and Try Again.
struct EnvironmentSelector: View {
    let environments: [RemoteEnvironment]
    let activeEnvironment: RemoteEnvironment?
    let isConnected: Bool
    let hasConnectionError: Bool
    let status: String
    /// Every shown Environment with its Host state; nil while only one is shown.
    var shown: [CardEnvironment]? = nil
    var canTryAgain: (CardEnvironment) -> Bool = { _ in false }
    var onTryAgain: (CardEnvironment) -> Void = { _ in }
    let onSelect: (String?) -> Void
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        Menu {
            if let shown {
                ForEach(shown, id: \.name) { environment in
                    Label("\(environment.name): \(environment.state.words(of: environment.name))",
                          systemImage: environment.state.isWarning ? "exclamationmark.triangle" : environment.state.isLive ? "checkmark" : "clock")
                    if canTryAgain(environment) {
                        Button("Try Again") { onTryAgain(environment) }
                            .accessibilityLabel("Try Again, \(environment.name)")
                    }
                }
                Divider()
            }
            Button { onSelect(nil) } label: {
                Label("Local", systemImage: activeEnvironment == nil ? "checkmark" : "desktopcomputer")
            }
            ForEach(environments) { environment in
                Button { onSelect(environment.name) } label: {
                    Label(environment.name, systemImage: activeEnvironment == environment ? "checkmark" : "cloud")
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
