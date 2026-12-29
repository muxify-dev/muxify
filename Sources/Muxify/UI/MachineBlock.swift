import MuxifyCore
import SwiftUI

/// The small block that names the Host of a card or of a palette row (ADR 0156). `BlockAfterTitle` puts it after the title.
struct MachineBlock: View {
    let name: Highlighted
    /// ⚠ before the name, while the Host state warns.
    var warns = false
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        HStack(spacing: 3) {
            if warns { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
            Text(name.attributed).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(fontSize.font(9.5, weight: .bold))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.1)))
    }
}

/// A title, and the block after it when there is one. The title gets the room first, and the block is cut to the rest,
/// on the title's first line. Next to a long title the block keeps room for a few letters. When that would leave the
/// title too narrow for a word, as on a Settled card in a narrow Sidebar, the block goes under the title.
struct BlockAfterTitle: Layout {
    let size: InterfaceFontSize

    private static let gap: CGFloat = 6
    /// The room that a long title leaves for the block, at 12.
    private static let leastBlock: CGFloat = 44
    /// The narrowest room of a title that wraps or is cut beside the block, at 12.
    private static let leastTitle: CGFloat = 80

    private struct Frames {
        let title: CGRect
        var block: CGRect?
        /// The centre of the title's first line.
        let titleLine: CGFloat

        var size: CGSize {
            let all = block.map(title.union) ?? title
            return CGSize(width: all.maxX, height: all.maxY)
        }
    }

    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Frames {
        guard let title = subviews.first else { return Frames(title: .zero, titleLine: 0) }
        let width = proposal.width ?? .infinity
        func placed(in room: CGFloat) -> Frames {
            let dimensions = title.dimensions(in: ProposedViewSize(width: room.isFinite ? max(0, room) : nil, height: nil))
            return Frames(title: CGRect(x: 0, y: 0, width: dimensions.width, height: dimensions.height), titleLine: dimensions[.titleLine])
        }
        guard subviews.count > 1 else { return placed(in: width) }
        let block = subviews[1].sizeThatFits(.unspecified)
        let room = width - Self.gap - min(block.width, size(Self.leastBlock))
        guard room >= size(Self.leastTitle) || title.sizeThatFits(.unspecified).width <= room else {
            var frames = placed(in: width)
            frames.block = CGRect(x: 0, y: frames.title.maxY + 2, width: min(block.width, width), height: block.height)
            return frames
        }
        var frames = placed(in: room)
        let x = frames.title.maxX + Self.gap
        frames.block = CGRect(x: x, y: max(0, frames.titleLine - block.height / 2), width: min(block.width, width - x), height: block.height)
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { frames(proposal, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(proposal, subviews)
        for (view, frame) in zip(subviews, [frames.title, frames.block].compactMap { $0 }) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        guide == .titleLine ? bounds.minY + frames(proposal, subviews).titleLine : nil
    }
}
