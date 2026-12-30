import MuxifyCore
import SwiftUI

extension View {
    /// Calls `action` with where this view stands against the visible part of the scroll view whose coordinate space is
    /// `viewport`, whose top is `visibleTop` points under the viewport's top. SwiftUI runs the check on each scroll step,
    /// but calls `action` only when its answer changes.
    func onEdgePlace(of viewport: String, visibleTop: CGFloat, indicatorHeight: CGFloat,
                     _ action: @escaping (EdgePlace) -> Void) -> some View {
        onGeometryChange(for: EdgePlace.self) { proxy in
            guard let visible = proxy.bounds(of: .named(viewport)) else { return EdgePlace() }
            return EdgePlace(top: -visible.minY, bottom: proxy.size.height - visible.minY, visibleTop: visibleTop,
                             visibleBottom: visible.height, indicatorHeight: indicatorHeight)
        } action: { action($0) }
    }

    /// Calls `action` with how far this view ends below the visible part of the scroll view whose coordinate space is
    /// `viewport`, from zero up to `limit`. Past `limit` the answer stays the same, so a long scroll calls `action` only
    /// near the end.
    func onOverhangingBottomEdge(of viewport: String, upTo limit: CGFloat, _ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            guard let visible = proxy.bounds(of: .named(viewport)) else { return 0 }
            return min(max(0, proxy.size.height - visible.maxY), limit)
        } action: { action($0) }
    }
}

/// The Bench line: the cards above it show and the cards below it are the Bench. A click shows or hides the Bench, a
/// drag drops the line between two cards, and Raise and Lower move it past one card (ADR 0106). It has no count and
/// no Agent marks, so it does not pull the user's attention to the Bench.
struct BenchLine: View {
    let isBenchShown: Bool
    let store: WorkspaceStore
    let drag: ListDrag<BoardDragID>
    /// The line and the cards the drag can reach, as the stack shows them now.
    let order: [StackSlot<BoardDragID>]
    /// The cards that are not Pinned, in list order: a drop anchors the line to one of them.
    let cards: [BoardCardID]
    @Environment(\.interfaceFontSize) private var fontSize
    @Environment(CardPointer.self) private var cardPointer: CardPointer?
    @Environment(\.scheduler) private var scheduler

    var body: some View {
        let title = isBenchShown ? "Hide Bench" : "Bench"
        HStack(spacing: 8) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            Text(title).font(fontSize.font(11, weight: .semibold)).lineLimit(1).fixedSize()
            Image(systemName: isBenchShown ? "chevron.up" : "chevron.down").font(fontSize.font(9, weight: .bold))
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: fontSize(20))
        .contentShape(Rectangle())
        .listDrag(.benchLine, drag: drag, isEnabled: store.canDragBenchLine, onTap: { store.toggleBench() }) { placement in
            store.moveBenchLine(after: anchor(of: placement))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(title)
        .accessibilityIdentifier("topics-bench-line")
        .accessibilityAction(.default) { store.toggleBench() }
        .accessibilityActions { moves }
        .contextMenu { moves }
        .onSidebarHover(gap: CardSpacing.card) { cardPointer?.pointer(isOnLine: $0, scheduler: scheduler) }
        .listDragItem(.benchLine, drag: drag, shown: order, cornerRadius: 6)
    }

    @ViewBuilder
    private var moves: some View {
        Button("Raise the Bench line") { store.moveBenchLine(.up) }
            .disabled(!store.canMoveBenchLine(.up))
        Button("Lower the Bench line") { store.moveBenchLine(.down) }
            .disabled(!store.canMoveBenchLine(.down))
    }

    /// The card that the line goes directly after when it lands at `placement`. Nil when the line lands above the first
    /// card, which the line can do, up to the first card that is not Pinned.
    private func anchor(of placement: DropPlacement<BoardDragID>) -> BoardCardID? {
        switch placement {
        case .after(.card(let card)): return card
        case .before(.card(let card)): return cards.firstIndex(of: card).flatMap { $0 > 0 ? cards[$0 - 1] : nil }
        case .before(.benchLine), .after(.benchLine), .before(.environmentCard), .after(.environmentCard): return nil
        }
    }
}

/// A pill over an edge of the Board that tells the user how many cards are past that edge: over the top of the
/// Bench area for the cards above it, under the block that sticks, or over the bottom of the list for the cards below.
/// A click scrolls the nearest hidden card into view. Near its edge it moves with the cards, so it slides in from under
/// the block, or out under the last card, and does not come or go in one frame.
struct EdgePill: View {
    enum Edge {
        case top, bottom
    }

    let edge: Edge
    let count: Int
    /// How far the pill has come in from its edge, which counts up to `height`: for the top, how far the Bench has
    /// scrolled under the block; for the bottom, how far the end of the list is below the bottom edge.
    let slide: CGFloat
    let theme: TerminalTheme?
    let action: () -> Void
    @Environment(\.interfaceFontSize) private var fontSize

    /// The band the pill lies in at 12: the pill and the room around it for its shadow. It holds the pill's text, so it
    /// grows with the Interface font size; the Bench's geometry keeps a card it reveals under the band at that size.
    static let designHeight: CGFloat = 30
    /// The room around the pill for its shadow, which does not grow.
    private static let margin: CGFloat = 4

    static func height(_ size: InterfaceFontSize) -> CGFloat { size(designHeight) }

    var body: some View {
        let capsule = Capsule(style: .continuous)
        let isTop = edge == .top
        let height = Self.height(fontSize)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isTop ? "arrow.up" : "arrow.down").font(fontSize.font(9, weight: .bold))
                Text("\(count) more").font(fontSize.font(11, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).frame(height: height - 2 * Self.margin)
            // The surface of an open card over the Sidebar's chrome, so the cards under it do not show through.
            .background(Color.primary.opacity(0.08))
            .chrome(theme: theme, material: .sidebar)
            .clipShape(capsule)
            .overlay { capsule.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
            .compositingGroup()
            .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
            .frame(maxWidth: .infinity).frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(y: isTop ? min(slide, height) - height : height - min(slide, height))
        .clipped()
        .accessibilityLabel("\(count) more \(isTop ? "above" : "below")")
        .accessibilityIdentifier(isTop ? "topics-more-above" : "topics-more-below")
    }
}
