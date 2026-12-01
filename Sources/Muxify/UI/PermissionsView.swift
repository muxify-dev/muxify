import AppKit
import MuxifyCore
import SwiftUI

/// The grants macOS checks for the Session Helper, one row each, and what to do about a missing one.
struct PermissionsView: View {
    let model: PermissionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Programs in your Sessions run under Muxify Session Helper, so they keep the network while Muxify updates. macOS checks these permissions for the Session Helper, not for Muxify.")
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("permissions-header")
            if let summary {
                Label(summary.text, systemImage: summary.allGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(summary.allGood ? Color.green : .orange)
                    .font(.headline)
                    .accessibilityIdentifier("permissions-summary")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Grant.allCases, id: \.self) { PermissionRow(grant: $0, model: model) }
                }
            }
            Text("Automation, Camera, Microphone, Files & Folders — macOS asks on first use.")
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("permissions-on-first-use")
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Check Again") { model.checkAgain() }
                    .disabled(model.isChecking)
                    .accessibilityIdentifier("permissions-check-again")
            }
        }
        .padding(20)
        .frame(width: 600, height: 640)
    }

    /// Nil until the helper answers. "All good" only when the helper has every grant, not only the needed ones.
    private var summary: (text: String, allGood: Bool)? {
        guard model.helper != nil else { return nil }
        let attention = Grant.allCases.filter(model.needsAttention)
        if Grant.allCases.allSatisfy({ model.state(of: $0) == .allowed }) {
            return ("All good: the Session Helper has every permission.", true)
        }
        if attention.isEmpty { return ("Nothing needs attention. You can give the optional permissions if a program needs them.", true) }
        return (attention.count == 1 ? "1 permission needs attention." : "\(attention.count) permissions need attention.", false)
    }
}

private struct PermissionRow: View {
    let grant: Grant
    let model: PermissionsModel
    /// Open at first for a grant that needs attention, so its steps are in view.
    @State private var showsSteps: Bool

    init(grant: Grant, model: PermissionsModel) {
        self.grant = grant
        self.model = model
        _showsSteps = State(initialValue: model.needsAttention(grant))
    }

    private var name: String {
        switch grant {
        case .localNetwork: "Local Network"
        case .accessibility: "Accessibility"
        case .fullDiskAccess: "Full Disk Access"
        }
    }

    private var failure: String {
        switch grant {
        case .localNetwork: "ssh, curl and database clients reach machines and containers on your LAN."
        case .accessibility: "Scripts that control other apps, such as osascript with System Events."
        case .fullDiskAccess: "Programs read Mail, Safari and other protected folders."
        }
    }

    private var settingsLink: String {
        switch grant {
        case .localNetwork: "Privacy_LocalNetwork"
        case .accessibility: "Privacy_Accessibility"
        case .fullDiskAccess: "Privacy_AllFiles"
        }
    }

    /// What the user does, step by step, and what each button makes happen, because macOS shows no prompt for most
    /// of these and System Settings lists only apps it already knows.
    private var steps: [String] {
        switch grant {
        case .localNetwork: [
            "Click Open System Settings. It opens Privacy & Security ▸ Local Network.",
            "Find Muxify Session Helper in the list and turn it on.",
            "If it is not in the list, start a program in a Session that connects to a machine on your LAN, such as ssh. macOS then asks for Muxify Session Helper: click Allow.",
            "Start your Sessions again. A Session that was running while the permission was missing can stay without the network.",
        ]
        case .accessibility: [
            "Click Request. macOS shows \"Muxify Session Helper would like to control this computer\": click Open System Settings. macOS shows this prompt only while the permission is missing, and maybe not again after you click Deny.",
            "If no prompt comes, click Open System Settings. It opens Privacy & Security ▸ Accessibility, and Finder shows Muxify Session Helper.",
            "Turn on Muxify Session Helper. If it is not in the list, drag it from Finder into the list, or click + and select it.",
            "Click Check Again.",
        ]
        case .fullDiskAccess: [
            "macOS never asks for Full Disk Access. You give it in System Settings only.",
            "Click Open System Settings. It opens Privacy & Security ▸ Full Disk Access, and Finder shows Muxify Session Helper.",
            "Drag Muxify Session Helper from Finder into the list, or click + and select it. Then turn it on.",
            "Start again the programs in your Panes that need it, and click Check Again.",
        ]
        }
    }

    private var isAllowed: Bool { model.state(of: grant) == .allowed }

    private var stateText: String {
        guard let state = model.state(of: grant) else { return model.isChecking ? "Checking…" : "Not checked" }
        return state == .allowed ? "✓ Allowed" : "Missing"
    }

    private var role: String {
        (grant.isNeeded ? "Needed" : "Optional") + (model.muxifyHas(grant) ? ", Muxify has it" : "")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name).font(.headline)
                    Text(role).font(.callout).foregroundStyle(.secondary)
                }
                Text(stateText)
                    .foregroundStyle(isAllowed ? Color.green : model.needsAttention(grant) ? .red : .secondary)
                    .accessibilityIdentifier("permissions-state-\(grant.rawValue)")
                Text(failure).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // An allowed grant has nothing to do, so it shows no steps and no buttons.
                if !isAllowed {
                    DisclosureGroup(isExpanded: $showsSteps) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                                Text("\(index + 1). \(step)").fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(.callout)
                        .padding(.top, 4)
                        .accessibilityIdentifier("permissions-steps-\(grant.rawValue)")
                    } label: {
                        Text("How to give it").font(.callout)
                    }
                    // A check that finds the grant missing opens its steps.
                    .onChange(of: model.needsAttention(grant)) { _, needs in if needs { showsSteps = true } }
                }
            }
            Spacer(minLength: 8)
            if !isAllowed {
                VStack(alignment: .trailing, spacing: 6) {
                    // macOS shows the Accessibility prompt only while the grant is missing.
                    if grant == .accessibility {
                        Button("Request") { Task.detached { SessionHelper.requestAccessibility() } }
                            .accessibilityIdentifier("permissions-request-accessibility")
                    }
                    Button("Open System Settings") { openSystemSettings() }
                        .accessibilityIdentifier("permissions-open-settings-\(grant.rawValue)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("permissions-row-\(grant.rawValue)")
    }

    /// Accessibility and Full Disk Access list apps by a "+" button, so the helper's app is shown in Finder to drag in.
    private func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsLink)") {
            NSWorkspace.shared.open(url)
        }
        guard grant != .localNetwork, let helper = SessionHelper.current else { return }
        let app = URL(fileURLWithPath: helper).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting([app])
    }
}
