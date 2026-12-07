import SwiftUI

/// The Extensions Button in the header of every App Window: shown while an Extension installed on this Mac differs
/// from the bundled copy. A click opens the Extensions Popover in this App Window; Muxify never opens it by itself
/// (docs/adr/0130-an-outdated-extension-shows-in-the-header.md).
struct ExtensionsButton: View {
    let model: ExtensionsModel
    @State private var showsPopover = false
    @State private var hovering = false
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        if model.showsButton {
            Button {
                showsPopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(fontSize.font(12, weight: .medium))
                    Text("Extensions outdated")
                        .font(fontSize.font(12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .frame(height: fontSize(22))
                .background(Capsule().fill(Color.orange.opacity(hovering ? 0.3 : 0.2)))
                .contentShape(Capsule())
                .widthUpTo(fontSize(240))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .actsOnFirstClick()
            .help("Extensions outdated")
            .accessibilityLabel("Extensions outdated")
            .accessibilityIdentifier("extensions-button")
            .popover(isPresented: $showsPopover, arrowEdge: .bottom) {
                ExtensionsPopover(model: model, close: { showsPopover = false })
                    .environment(\.interfaceFontSize, fontSize)
            }
            .padding(.trailing, 8)
        }
    }
}

/// The Extensions Popover: each outdated Agent with its parts, and Not now or Update Extensions.
private struct ExtensionsPopover: View {
    let model: ExtensionsModel
    let close: () -> Void
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(fontSize.font(13))
                Text("Extensions Outdated")
                    .font(fontSize.font(13, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.outdated, id: \.agent) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line.displayName)
                            .font(fontSize.font(11, weight: .medium))
                        Text(line.parts.joined(separator: ", "))
                            .font(fontSize.font(11))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("extensions-agent-\(line.agent)")
                }
            }
            Text("Update copies the bundled files and adds missing hook entries to settings.json and hooks.json. Each gets a .bak first.")
                .font(fontSize.font(11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Not now") { close(); model.notNow() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("extensions-not-now")
                Spacer()
                Button("Update Extensions") { close(); model.update() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("extensions-update")
            }
            .controlSize(fontSize.systemControlSize(at: .small))
            .font(fontSize.font(11))
        }
        .padding(16)
        .frame(width: fontSize(320))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extensions-popover")
    }
}
