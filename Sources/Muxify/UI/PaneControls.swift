import SwiftUI
import MuxifyCore

/// A control of the Pane under the pointer, in the order they show.
enum PaneControl: CaseIterable {
    case chatView, zoom, splitRight, splitDown, close

    func title(zoomed: Bool, chat: Bool) -> String {
        switch self {
        case .chatView: chat ? "Show Terminal View" : "Show Chat View"
        case .zoom: zoomed ? "End Zoom" : "Zoom Pane"
        case .splitRight: "Split Pane Right"
        case .splitDown: "Split Pane Down"
        case .close: "Close Pane"
        }
    }

    func symbol(zoomed: Bool, chat: Bool) -> String {
        switch self {
        case .chatView: chat ? "terminal" : "text.bubble"
        case .zoom: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        case .splitRight: "rectangle.split.2x1"
        case .splitDown: "rectangle.split.1x2"
        case .close: "xmark"
        }
    }

    var identifier: String {
        switch self {
        case .chatView: "pane-chat-view"
        case .zoom: "pane-zoom"
        case .splitRight: "pane-split-right"
        case .splitDown: "pane-split-down"
        case .close: "pane-close"
        }
    }
}

/// The controls of the Pane under the pointer, at its top right over the Pane, so the Panes keep their size. It takes
/// pointer events only on its buttons. A Pane too small for them has none.
struct PaneControlsOverlay: View {
    let store: WorkspaceStore
    /// The Find bar, or the Pane's "Answer here" bar, while one shows: the controls stay below it.
    let bar: (TmuxPane) -> CGRect?
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        if let hovered = store.hoveredPane {
            let area = area(of: hovered.frame, pane: hovered.pane)
            ViewThatFits {
                PaneButtons(store: store, pane: hovered.pane)
                Color.clear.frame(width: 0, height: 0)
            }
            .frame(width: area.width, height: area.height, alignment: .topTrailing)
            .offset(x: area.minX, y: area.minY)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func area(of frame: CGRect, pane: TmuxPane) -> CGRect {
        var area = frame.insetBy(dx: min(4, frame.width / 2), dy: min(4, frame.height / 2))
        // A Chat View's Status line, or its way back from a sub-agent, is a button along its top.
        if store.showsChat(pane) {
            let line = min(area.height, fontSize(28))
            area.origin.y += line
            area.size.height -= line
        }
        if let bar = bar(pane), bar.intersects(area) {
            area.size.height = max(0, area.maxY - bar.maxY - 4)
            area.origin.y = bar.maxY + 4
        }
        return area
    }
}

private struct PaneButtons: View {
    let store: WorkspaceStore
    let pane: TmuxPane
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        let zoomed = store.selectedWindow?.isZoomed == true
        let chat = store.showsChat(pane)
        HStack(spacing: 2) {
            ForEach(store.paneControls(of: pane), id: \.self) { control in
                Button { store.run(control, on: pane) } label: {
                    Image(systemName: control.symbol(zoomed: zoomed, chat: chat))
                        .frame(width: fontSize(22), height: fontSize(20))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(control.title(zoomed: zoomed, chat: chat))
                .accessibilityLabel(control.title(zoomed: zoomed, chat: chat))
                .accessibilityIdentifier(control.identifier)
            }
        }
        .font(fontSize.font(.body))
        .padding(2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
        .fixedSize()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TerminalArea.space)) } action: { store.paneOverlays["controls"] = $0 }
        .onDisappear { store.paneOverlays["controls"] = nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pane-controls")
    }
}
