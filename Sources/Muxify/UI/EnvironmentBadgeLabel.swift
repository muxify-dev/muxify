import SwiftUI
import MuxifyCore

/// Blue identifies a Remote Environment, even while its SSH connection is down.
/// Connection status is a separate indicator; Local keeps neutral chrome.
struct EnvironmentBadgeLabel: View {
    let name: String
    let isRemote: Bool
    let isConnected: Bool
    let hasConnectionError: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.interfaceFontSize) private var fontSize

    enum Indicator { case none, connecting, disconnected }

    var indicator: Indicator {
        guard isRemote, !isConnected else { return .none }
        return hasConnectionError ? .disconnected : .connecting
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isRemote ? "cloud.fill" : "desktopcomputer")
                .accessibilityHidden(true)
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
            switch indicator {
            case .none:
                EmptyView()
            case .connecting:
                // Keep the activity indicator in SwiftUI, like the rest of the badge.
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { context in
                    Circle()
                        .trim(from: 0.1, to: 0.85)
                        .stroke(.white, style: StrokeStyle(lineWidth: fontSize(1.5), lineCap: .round))
                        .rotationEffect(.degrees(reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
                .frame(width: fontSize(10), height: fontSize(10))
                .accessibilityHidden(true)
            case .disconnected:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(fontSize.font(10))
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.down")
                .font(fontSize.font(8, weight: .semibold))
                .accessibilityHidden(true)
        }
        .modifier(EnvironmentCapsule(isRemote: isRemote))
    }
}

/// The capsule of the header's Environment badge: blue on a Host, neutral on Local.
private struct EnvironmentCapsule: ViewModifier {
    let isRemote: Bool
    @Environment(\.interfaceFontSize) private var fontSize

    /// A slightly deeper blue keeps small white text readable in both themes.
    private static let remoteBlue = Color(red: 0.12, green: 0.35, blue: 0.76)

    func body(content: Content) -> some View {
        content
            .font(fontSize.font(12, weight: isRemote ? .medium : .regular))
            .foregroundStyle(isRemote ? Color.white : Color.primary)
            .padding(.horizontal, 8)
            .frame(height: fontSize(22))
            .background(Capsule().fill(isRemote ? Self.remoteBlue : Color.primary.opacity(0.05)))
            .contentShape(Capsule())
    }
}

/// The status button's label while more than one Environment is shown (ADR 0141, ADR 0149): the one that the App Window
/// is on, "+2" for two others, then how many are not live, after ⚠ when one warns, or after a spinner when one has
/// connected for 0.5 s. A long name is cut before the counts.
struct EnvironmentStatusLabel: View {
    let name: String
    let isRemote: Bool
    /// Every shown Environment, the one that the App Window is on too.
    let shown: [CardEnvironment]
    @Environment(\.interfaceFontSize) private var fontSize
    @Environment(\.colorScheme) private var colorScheme

    /// The Environments the label counts: a connect shorter than 0.5 s counts as live, so it shows nothing.
    static func notLive(_ shown: [CardEnvironment]) -> Int {
        shown.filter { !$0.state.isLive && $0.state != .connecting(isSlow: false) }.count
    }

    static func others(_ shown: [CardEnvironment]) -> String { "+\(shown.count - 1)" }

    static func spoken(on name: String, _ shown: [CardEnvironment]) -> String {
        let count = notLive(shown)
        return "\(name), \(shown.count) Environments shown" + (count == 0 ? "" : ", \(count) not live")
    }

    var body: some View {
        let count = Self.notLive(shown)
        HStack(spacing: 5) {
            Image(systemName: isRemote ? "cloud.fill" : "desktopcomputer")
                .accessibilityHidden(true)
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(Self.others(shown)).monospacedDigit().fixedSize().accessibilityHidden(true)
            if count > 0 {
                if shown.contains(where: \.state.isWarning) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(fontSize.font(10))
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                        .environment(\.colorScheme, isRemote ? .dark : colorScheme)
                }
                Text("\(count)").monospacedDigit().fixedSize().accessibilityHidden(true)
            }
            Image(systemName: "chevron.down")
                .font(fontSize.font(8, weight: .semibold))
                .accessibilityHidden(true)
        }
        .modifier(EnvironmentCapsule(isRemote: isRemote))
    }
}
