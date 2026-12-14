import AppKit
import MuxifyCore
import SwiftUI

/// Where an item dragged in a list lands: before or after another item of the list.
enum DropPlacement<ID: Hashable>: Equatable {
    case before(ID)
    case after(ID)

    var anchor: ID {
        switch self {
        case .before(let id), .after(let id): return id
        }
    }

    /// `list` with `id` moved here; `list` itself when the anchor is not in it.
    func placing(_ id: ID, in list: [ID]) -> [ID] {
        var rest = list.filter { $0 != id }
        guard let index = rest.firstIndex(of: anchor) else { return list }
        switch self {
        case .before: rest.insert(id, at: index)
        case .after: rest.insert(id, at: index + 1)
        }
        return rest
    }

    /// `slots` with `id` moved here. The fixed slots keep their places, and the items fill the others in their new order.
    func placing(_ id: ID, in slots: [StackSlot<ID>]) -> [StackSlot<ID>] {
        var items = placing(id, in: slots.compactMap(\.item)).makeIterator()
        return slots.compactMap { slot in slot.item == nil ? slot : items.next().map(StackSlot.item) }
    }
}

/// A place in a list's stack: an item that a drag moves, or a fixed view between the items, such as a line. A fixed
/// view keeps the number of slots above it, so it slides only when the items above it change height.
enum StackSlot<ID: Hashable>: Hashable {
    case item(ID)
    case fixed(String)

    var item: ID? {
        if case .item(let id) = self { return id }
        return nil
    }
}

/// A list's slots stacked by their heights, with `spacing` between two slots, measured from the top of the first.
struct StackLayout<ID: Hashable> {
    var heights: [StackSlot<ID>: CGFloat]
    var spacing: CGFloat
    /// How far the slots after the list's last fixed slot stand above their stacked place: the scroll of the area they
    /// scroll in alone, such as the Bench under the line, while the slots up to the fixed ones stay. Zero in a list
    /// with one scroll, so every top, landing and bound is in the terms of the screen.
    var areaScroll: CGFloat = 0
    /// Items that are dividers, such as the Bench line: a card that crosses one lands next to it on the far side, or
    /// next to a card there, and one moves among the cards. Like a fixed slot, an item of this set ends the area that
    /// scrolls alone.
    var dividerItems: Set<ID> = []

    private func isDivider(_ slot: StackSlot<ID>) -> Bool {
        slot.item.map(dividerItems.contains) ?? false
    }

    private func endsScrollingArea(_ slot: StackSlot<ID>) -> Bool {
        slot.item == nil || isDivider(slot)
    }

    func top(of slot: StackSlot<ID>, in order: [StackSlot<ID>]) -> CGFloat {
        var top: CGFloat = 0
        for other in order {
            if other == slot { break }
            top += height(other) + spacing
        }
        guard areaScroll != 0, let index = order.firstIndex(of: slot),
              let lastFixed = order.lastIndex(where: endsScrollingArea), index > lastFixed else { return top }
        return top - areaScroll
    }

    func height(_ slot: StackSlot<ID>) -> CGFloat { heights[slot] ?? 0 }

    /// Where `id` lands with the pointer at `probe`, a y in the stack: before the first item above it whose middle the
    /// probe passed, after the last item below it whose middle the probe passed, or nil at its own place. The probe is
    /// the pointer, not an edge of the item, so a tall item and a short one land at the same pointer position.
    /// A fixed slot is no place to land, so the item passes it as it passes the gap between two items. Past the middle
    /// of a divider, with no item on its far side passed yet, the item lands next to the divider on that side: last
    /// above it from below, first below it from above. Past an item there, it lands next to that item.
    func placement(of id: ID, at probe: CGFloat, in order: [StackSlot<ID>]) -> DropPlacement<ID>? {
        guard let index = order.firstIndex(of: .item(id)) else { return nil }
        let middle = { (slot: StackSlot<ID>) in self.top(of: slot, in: order) + self.height(slot) / 2 }
        let isAnchor = { (slot: StackSlot<ID>) in slot.item != nil && !self.isDivider(slot) }
        let lines = dividerItems.contains(id) ? [] : order.indices.filter { isDivider(order[$0]) }
        let above = order[..<index].firstIndex { isAnchor($0) && probe < middle($0) }
        if let line = lines.last(where: { $0 < index }), probe < middle(order[line]), above.map({ $0 > line }) ?? true {
            return order[..<line].last(where: isAnchor).map { .after($0.item!) } ?? .before(order[line].item!)
        }
        if let above { return .before(order[above].item!) }
        let below = order[(index + 1)...].lastIndex { isAnchor($0) && probe > middle($0) }
        if let line = lines.first(where: { $0 > index }), probe > middle(order[line]), below.map({ $0 < line }) ?? true {
            return order[(line + 1)...].first(where: isAnchor).map { .before($0.item!) } ?? .after(order[line].item!)
        }
        return below.map { .after(order[$0].item!) }
    }

    /// Whether the card `id`, with the pointer at `probe`, is past the middle of a divider that it stands on one side
    /// of: the list shows what lies across it. A divider is never across.
    func isAcross(_ id: ID, at probe: CGFloat, in order: [StackSlot<ID>]) -> Bool {
        guard let index = order.firstIndex(of: .item(id)), !dividerItems.contains(id) else { return false }
        let middle = { (slot: StackSlot<ID>) in self.top(of: slot, in: order) + self.height(slot) / 2 }
        let lines = order.indices.filter { isDivider(order[$0]) }
        if let below = lines.first(where: { $0 > index }), probe > middle(order[below]) { return true }
        if let above = lines.last(where: { $0 < index }), probe < middle(order[above]) { return true }
        return false
    }

    /// `translation` held so `id` stays within the list, from the top of its first item to the bottom of its last, and
    /// moves up no more than `headroom` and down no more than `footroom`. An item that is already past the headroom
    /// does not move up at all, and one past the footroom does not move down. With a divider in the list, it can go
    /// down to the bottom of the view, past a divider that ends the list: the pointer, not the item's bottom edge,
    /// decides when it crosses. Without a known footroom, its bottom stops at the end of the last slot.
    func bounded(_ translation: CGFloat, of id: ID, in order: [StackSlot<ID>], headroom: CGFloat = .infinity,
                 footroom: CGFloat = .infinity) -> CGFloat {
        guard let first = order.first(where: { $0.item != nil }), let last = order.last(where: { $0.item != nil }) else {
            return translation
        }
        let top = top(of: .item(id), in: order)
        let low = max(self.top(of: first, in: order) - top, -max(headroom, 0))
        var high = max(low, self.top(of: last, in: order) + height(last) - top - height(.item(id)))
        if order.contains(where: isDivider), let end = order.last {
            high = max(high, footroom.isFinite ? footroom : self.top(of: end, in: order) + height(end) - top - height(.item(id)))
        }
        high = max(low, min(high, max(footroom, 0)))
        return min(max(translation, low), high)
    }
}

/// Where an item stands in its scroll view: its height, how far its top is below the visible top (or below a header
/// that sticks there), how far its bottom is above the visible bottom, and its top in the window.
struct ItemPlace: Equatable {
    var height: CGFloat
    var visibleTop: CGFloat
    var footroom: CGFloat
    var windowTop: CGFloat
}

/// The drag of a list's items. A press that moves a few points lifts the item at once, and a press that lets go before
/// that is a click. The lifted item follows the pointer, and the items it passes slide aside to leave a placeholder
/// where it would land. Let go, it glides into the placeholder and stays there until the list shows the new order, so
/// nothing jumps. A list with a divider, such as the Bench line, lets the lifted item cross it: past its middle, the
/// item lands next to it on the other side, or next to the item it passed there. A list holds one for all its items,
/// since only one item moves at a time.
@MainActor @Observable
final class ListDrag<ID: Hashable> {
    enum Phase: Equatable {
        case idle
        case pressing(ID)
        case lifted(ID)
        /// Let go: the item glides to where it lands and stays there until the list shows the new order.
        case settling(ID)
    }

    /// How long a dropped item waits for the list to show the new order before the list goes back to the order it shows.
    private static var settleLimit: Duration { .seconds(3) }
    /// A lifted item grows by this much around this point.
    static var liftScale: CGFloat { 1.03 }
    static var liftAnchor: UnitPoint { UnitPoint(x: 0.5, y: 0.3) }
    /// A pressed item sinks to this until it lifts or the press ends, so the handle shows it is ready to drag.
    static var pressScale: CGFloat { 0.98 }

    private(set) var phase: Phase = .idle
    /// How far the lifted item follows the pointer. Only the lifted item reads it, so the others do not draw again as the
    /// pointer moves.
    private(set) var translation: CGFloat = 0
    /// Where the lifted item would land; nil at its own place.
    private(set) var landing: DropPlacement<ID>?
    /// Whether the lifted item is past the middle of a divider on the other side of it, as when a card above the Bench
    /// line crossed it.
    private(set) var isAcross = false
    /// The pointer's y in the window while an item is lifted, nil otherwise. The list reads it to scroll at its edges.
    private(set) var pointer: CGFloat?
    /// The items' heights when the item lifted, and of the items that came into its list since.
    private(set) var layout: StackLayout<ID>
    @ObservationIgnored private var heights: [StackSlot<ID>: CGFloat] = [:]
    /// Where each item stands in the visible part of its scroll view.
    @ObservationIgnored private var places: [ID: ItemPlace] = [:]
    /// How far the lifted item may move up before its top leaves the visible part of the scroll view, and down before
    /// its bottom does.
    @ObservationIgnored private var headroom: CGFloat = .infinity
    @ObservationIgnored private var footroom: CGFloat = .infinity
    /// How far the lifted item's place moved up since the lift, as when the list scrolled under it. The item moves down
    /// as far, so it stays under the pointer.
    @ObservationIgnored private var placeShift: CGFloat = 0
    /// Each item's list as its stack shows it now. One drag can serve several lists, such as the Pinned Topics and the others.
    @ObservationIgnored private var lists: [ID: [StackSlot<ID>]] = [:]
    /// The lifted item's list as its stack shows it.
    @ObservationIgnored private var order: [StackSlot<ID>] = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// How far the pointer moved since the lift, before `bounded`.
    @ObservationIgnored private var rawTranslation: CGFloat = 0
    /// How far below the lifted item's top the pointer pressed it.
    @ObservationIgnored private var grab: CGFloat = 0

    /// `spacing` is the room between two items in the list's stack. `dividerItems` are the items that divide the list, such
    /// as the Bench line, which the user can drag: a card lands next to one on its far side, and one lands between cards.
    init(spacing: CGFloat, dividerItems: Set<ID> = []) {
        layout = StackLayout(heights: [:], spacing: spacing, dividerItems: dividerItems)
    }

    var dragged: ID? {
        switch phase {
        case .lifted(let id), .settling(let id): return id
        default: return nil
        }
    }

    /// Where the lifted item lands next to another item; nil at its own place.
    var placement: DropPlacement<ID>? { landing }

    /// How far `slot` moves from its place in `shown`, its list as the stack shows it now, to its place in the order
    /// that the dragged item's placement makes. Zero once the stack shows that order.
    func shift(of slot: StackSlot<ID>, in shown: [StackSlot<ID>]) -> CGFloat {
        guard let dragged, let placement, shown.contains(.item(dragged)) else { return 0 }
        return layout.top(of: slot, in: placement.placing(dragged, in: shown)) - layout.top(of: slot, in: shown)
    }

    /// An item reports its place in the scroll view each time it changes. When the lifted item's place moves, as when
    /// the list scrolls under a pointer that rests, the item keeps its place under the pointer and finds where it lands.
    func measure(_ id: ID, _ place: ItemPlace) {
        heights[.item(id)] = place.height
        let before = places[id]
        places[id] = place
        guard phase == .lifted(id), let before, before.visibleTop != place.visibleTop else { return }
        placeShift += before.visibleTop - place.visibleTop
        fitBounds(of: id)
        land(id)
    }

    /// A fixed view reports its height each time it changes.
    func measure(_ slot: StackSlot<ID>, height: CGFloat) {
        heights[slot] = height
    }

    func show(_ shown: [StackSlot<ID>], at id: ID) {
        lists[id] = shown
        switch phase {
        case .lifted(id):
            order = shown
            updateLayout()
        case .settling(id):
            guard let placement, placement.placing(id, in: shown) == shown else { return }
            finish()
        default:
            break
        }
    }

    private func finish() {
        timer?.cancel()
        withTransaction(Transaction(animation: nil)) {
            pointer = nil
            phase = .idle
            landing = nil
            isAcross = false
        }
    }

    private func updateLayout() {
        let measured = Set(order)
        let heights = heights.filter { measured.contains($0.key) }
        if heights != layout.heights { layout.heights = heights }
    }

    /// How the item `id` is scaled now: a pressed item sinks, but not with Reduce Motion on, and a lifted item grows.
    func scale(of id: ID, reducesMotion: Bool) -> CGFloat {
        switch phase {
        case .pressing(id):
            return reducesMotion ? 1 : Self.pressScale
        case .lifted(id):
            return Self.liftScale
        default:
            return 1
        }
    }

    func press(_ id: ID) {
        timer?.cancel()
        withTransaction(Transaction(animation: nil)) {
            landing = nil
            isAcross = false
        }
        phase = .pressing(id)
    }

    /// The pressed item moved far enough to be a drag. The press was at `pressedAt` in the window.
    func lift(_ id: ID, pressedAt: CGFloat) {
        guard phase == .pressing(id) else { return }
        order = lists[id] ?? [.item(id)]
        updateLayout()
        placeShift = 0
        grab = min(max(pressedAt - (places[id]?.windowTop ?? pressedAt), 0), layout.height(.item(id)))
        fitBounds(of: id)
        translation = 0
        withAnimation(.spring(duration: 0.25, bounce: 0.3)) { phase = .lifted(id) }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        NSCursor.closedHand.push()
    }

    /// Grown by the lift, the item's top stands a little higher than its place and its bottom a little lower.
    private func fitBounds(of id: ID) {
        let place = places[id], height = layout.height(.item(id))
        headroom = (place?.visibleTop ?? .infinity) - (Self.liftScale - 1) * Self.liftAnchor.y * height
        footroom = (place?.footroom ?? .infinity) - (Self.liftScale - 1) * (1 - Self.liftAnchor.y) * height
    }

    /// The lifted item moved `translation` down with the pointer, which is at `pointer` in the window.
    func follow(_ id: ID, translation: CGFloat, pointer: CGFloat? = nil) {
        guard phase == .lifted(id) else { return }
        rawTranslation = translation
        if self.pointer != pointer { self.pointer = pointer }
        land(id)
    }

    private func land(_ id: ID) {
        updateLayout()
        self.translation = layout.bounded(rawTranslation + placeShift, of: id, in: order, headroom: headroom,
                                          footroom: footroom)
        // The pointer, kept on the item where `bounded` stops it: so it reaches no item out of view, and still crosses
        // a divider that ends the list.
        let place = layout.top(of: .item(id), in: order), drawn = place + self.translation
        let probe = min(max(place + grab + rawTranslation + placeShift, drawn), drawn + layout.height(.item(id)))
        let isAcross = layout.isAcross(id, at: probe, in: order)
        if isAcross != self.isAcross { self.isAcross = isAcross }
        let landing = layout.placement(of: id, at: probe, in: order)
        guard landing != self.landing else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.15)) { self.landing = landing }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// The area after the list's last fixed slot scrolled to `scroll`. The stack shows its items there, and a lifted
    /// item finds where it lands again, as the pointer did not move.
    func scrollArea(by scroll: CGFloat) {
        guard layout.areaScroll != scroll else { return }
        layout.areaScroll = scroll
        reland()
    }

    /// `follow` without a new event from the pointer: the places under it moved.
    private func reland() {
        guard case .lifted(let id) = phase else { return }
        land(id)
    }

    /// The pointer moved on an item that cannot move: the press is neither a click nor a drag.
    func cancel() {
        timer?.cancel()
        pointer = nil
        withAnimation(.spring(duration: 0.25)) { phase = .idle }
    }

    /// The press on `id` ended: a click if the item did not lift. A lifted item glides to where it lands, and `onDrop`
    /// gets its placement once it is there; with no placement it glides back.
    /// `scheduler` is the clock of the wait for the list after a drop: the view's.
    func end(_ id: ID, scheduler: any Scheduler = SystemScheduler.shared, onTap: () -> Void,
             onDrop: @escaping (DropPlacement<ID>) -> Void) {
        timer?.cancel()
        switch phase {
        case .pressing(id):
            phase = .idle
            onTap()
        case .lifted(id):
            NSCursor.pop()
            pointer = nil
            let placement = placement
            if placement == nil { landing = nil }
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) {
                phase = .settling(id)
            } completion: { [weak self] in
                guard let self, phase == .settling(id) else { return }
                guard let placement else {
                    phase = .idle
                    return
                }
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                // The list shows the new order at once or after tmux answers; `show` then ends the drag.
                onDrop(placement)
                waitForTheList(of: id, scheduler: scheduler)
            }
        default:
            break
        }
    }

    private func waitForTheList(of id: ID, scheduler: any Scheduler) {
        timer = Task { [weak self] in
            try? await scheduler.sleep(for: Self.settleLimit)
            guard let self, !Task.isCancelled, dragged == id else { return }
            withAnimation(.spring(duration: 0.3)) {
                self.phase = .idle
                self.landing = nil
                self.isAcross = false
            }
        }
    }

    /// The press on `id` stopped without an end, as when its view went away: a lifted item glides back.
    func abandon(_ id: ID) {
        switch phase {
        case .pressing(id):
            cancel()
        case .lifted(id):
            NSCursor.pop()
            pointer = nil
            withAnimation(.spring(duration: 0.3)) {
                phase = .idle
                landing = nil
                isAcross = false
            }
        default:
            break
        }
    }
}

private struct ListDragHandle<ID: Hashable>: ViewModifier {
    let id: ID
    let drag: ListDrag<ID>
    let isEnabled: Bool
    let onTap: () -> Void
    let onDrop: (DropPlacement<ID>) -> Void

    /// The pointer moved on an item that cannot move: the press is neither a click nor a drag.
    @State private var cancelled = false
    @GestureState private var isPressed = false
    @Environment(\.scheduler) private var scheduler

    /// How far the pointer moves before the press is a drag; a press that moves less is still a click.
    private static var slop: CGFloat { 4 }

    func body(content: Content) -> some View {
        // Before the gestures inside, such as a Window row's Button, which then keeps only its accessibility press.
        content.highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged(changed)
            .onEnded(ended))
            .takesFirstClick()
            .opensHandOnHover(isEnabled)
            .onChange(of: isPressed) { _, pressed in
                if !pressed { drag.abandon(id) }
            }
    }

    private func changed(_ value: DragGesture.Value) {
        guard !cancelled else { return }
        switch drag.phase {
        case .lifted(id):
            drag.follow(id, translation: value.translation.height, pointer: value.location.y)
        case .pressing(id):
            guard hypot(value.translation.width, value.translation.height) > Self.slop else { return }
            if isEnabled {
                drag.lift(id, pressedAt: value.startLocation.y)
                drag.follow(id, translation: value.translation.height, pointer: value.location.y)
            } else {
                cancelled = true
                drag.cancel()
            }
        default:
            drag.press(id)
        }
    }

    private func ended(_ value: DragGesture.Value) {
        guard !cancelled else {
            cancelled = false
            return
        }
        drag.end(id, scheduler: scheduler, onTap: onTap, onDrop: onDrop)
    }
}

/// Before macOS 15, which has no pointer style: the open hand pushed while the pointer is over a draggable handle, as
/// the Agents divider pushes its resize cursor.
private struct OpenHandCursor: ViewModifier {
    let isEnabled: Bool
    @State private var isHovered = false
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { isHovered = $0 }
            .onChange(of: isHovered && isEnabled) { _, shows in show(shows) }
            .onDisappear { show(false) }
    }

    private func show(_ shows: Bool) {
        guard shows != pushed else { return }
        pushed = shows
        if shows { NSCursor.openHand.push() } else { NSCursor.pop() }
    }
}

private struct ListDragItem<ID: Hashable>: ViewModifier {
    let id: ID
    let drag: ListDrag<ID>
    let shown: [StackSlot<ID>]
    let cornerRadius: CGFloat
    @Environment(\.chromeTheme) private var chromeTheme
    @Environment(\.dragTopInset) private var topInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isPressed = drag.phase == .pressing(id)
        let isLifted = drag.phase == .lifted(id)
        let isDragged = isLifted || drag.phase == .settling(id)
        // Its own place in the new order for the dropped item, the placeholder's place for the lifted one, and for the
        // others the place they slide aside to.
        let shift = drag.shift(of: .item(id), in: shown)
        content
            .transformEnvironment(\.isLiftedByDrag) { if isLifted { $0 = true } }
            .background {
                // Pressed, the item stands on the plate it lifts with, so the press shows before the pointer moves.
                if isLifted || isPressed { plate.transition(.opacity) }
            }
            .scaleEffect(drag.scale(of: id, reducesMotion: reduceMotion), anchor: ListDrag<ID>.liftAnchor)
            .shadow(color: .black.opacity(isLifted ? 0.4 : 0), radius: isLifted ? 14 : 0, y: isLifted ? 10 : 0)
            .animation(.spring(duration: 0.25, bounce: 0.3), value: isLifted)
            // Outside the lift's spring, which wins when the press becomes a lift.
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .offset(y: isLifted ? drag.translation : shift)
            // The lifted item stays under the pointer while the others slide; let go, it glides.
            .transaction { if isLifted { $0.animation = nil } }
            .background(alignment: .top) {
                if isLifted { DropSlot(cornerRadius: cornerRadius).offset(y: shift).transition(.opacity) }
            }
            // Its place without its own offset, in the visible part of the list's scroll view.
            .onGeometryChange(for: ItemPlace.self) { proxy in
                let frame = proxy.frame(in: .scrollView)
                let footroom = proxy.bounds(of: .scrollView).map { $0.maxY - frame.height } ?? .infinity
                return ItemPlace(height: frame.height, visibleTop: frame.minY - topInset, footroom: footroom,
                                 windowTop: proxy.frame(in: .global).minY)
            } action: { drag.measure(id, $0) }
            .onChange(of: shown, initial: true) { _, shown in drag.show(shown, at: id) }
            // The Window or Session it stands for went away while it was lifted.
            .onDisappear { drag.abandon(id) }
            // Last, so the stack around the item sees it.
            .zIndex(isDragged ? 30 : 0)
    }

    /// What the lifted item stands on, so the items it passes over do not show through it.
    private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            Color.clear.chrome(theme: chromeTheme, material: .sidebar)
            Color.primary.opacity(0.1)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
    }
}

private struct LiftedByDragKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The view is in an item that a `ListDrag` lifted: it follows the pointer, not its place in the list.
    var isLiftedByDrag: Bool {
        get { self[LiftedByDragKey.self] }
        set { self[LiftedByDragKey.self] = newValue }
    }
}

private struct DragTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// How far below the top of the scroll view a lifted item stops: the bottom of a card header that sticks there.
    var dragTopInset: CGFloat {
        get { self[DragTopInsetKey.self] }
        set { self[DragTopInsetKey.self] = newValue }
    }
}

private struct ScrollTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Where the visible part of the scroll view starts for this view, below the scroll view's top: the bottom of a
    /// block that sticks there, such as the cards above the Bench line over the Bench. An open card's header sticks at it.
    var scrollTopInset: CGFloat {
        get { self[ScrollTopInsetKey.self] }
        set { self[ScrollTopInsetKey.self] = newValue }
    }
}

/// A fixed view between a `ListDrag` list's items, such as a line: it slides as the items above it make room for the
/// lifted one, and it is no place to land.
private struct ListDragFixed<ID: Hashable>: ViewModifier {
    let key: String
    let drag: ListDrag<ID>
    let shown: [StackSlot<ID>]

    func body(content: Content) -> some View {
        content
            .offset(y: drag.shift(of: .fixed(key), in: shown))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                drag.measure(.fixed(key), height: height)
            }
    }
}

/// The place a lifted item would land: a slot of its size, outlined.
private struct DropSlot: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color.accentColor.opacity(0.08))
            .overlay { shape.strokeBorder(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) }
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Drop here")
            .accessibilityIdentifier("list-drag-drop-slot")
    }
}

extension View {
    /// Makes the view the handle of a `ListDrag` item: a click calls `onTap`, a press that moves lifts the item, and
    /// letting go of a lifted item calls `onDrop` with its placement once it glided there. While disabled, a press that
    /// moves does nothing and a click still works.
    func listDrag<ID: Hashable>(_ id: ID, drag: ListDrag<ID>, isEnabled: Bool = true, onTap: @escaping () -> Void,
                                     onDrop: @escaping (DropPlacement<ID>) -> Void) -> some View {
        modifier(ListDragHandle(id: id, drag: drag, isEnabled: isEnabled, onTap: onTap, onDrop: onDrop))
    }

    /// Makes the view an item of a `ListDrag` list, whose handle may be the view or a part of it. `shown` is its
    /// list as the stack shows it now: the items it can reach in a drag. `cornerRadius` is the item's corners, for the
    /// plate it stands on while lifted and the placeholder where it would land.
    func listDragItem<ID: Hashable>(_ id: ID, drag: ListDrag<ID>, shown: [ID], cornerRadius: CGFloat) -> some View {
        listDragItem(id, drag: drag, shown: shown.map(StackSlot.item), cornerRadius: cornerRadius)
    }

    /// `listDragItem` in a list that also has fixed views, made with `listDragFixed`, between its items.
    func listDragItem<ID: Hashable>(_ id: ID, drag: ListDrag<ID>, shown: [StackSlot<ID>], cornerRadius: CGFloat) -> some View {
        modifier(ListDragItem(id: id, drag: drag, shown: shown, cornerRadius: cornerRadius))
    }

    /// Makes the view the fixed slot `key` of a `ListDrag` list: the items move past it, and it keeps its place among
    /// them. `shown` is the list as the stack shows it now.
    func listDragFixed<ID: Hashable>(_ key: String, drag: ListDrag<ID>, shown: [StackSlot<ID>]) -> some View {
        modifier(ListDragFixed(key: key, drag: drag, shown: shown))
    }

    /// The open hand over a handle that a press can drag, and the system's pointer over one that cannot.
    @ViewBuilder
    func opensHandOnHover(_ isEnabled: Bool) -> some View {
        if #available(macOS 15, *) {
            pointerStyle(isEnabled ? .grabIdle : nil)
        } else {
            modifier(OpenHandCursor(isEnabled: isEnabled))
        }
    }

    /// A press in a window that is not key reaches this view's gestures, so a click or a drag works on the first click.
    @ViewBuilder
    func takesFirstClick() -> some View {
        if #available(macOS 15, *) { allowsWindowActivationEvents(true) } else { self }
    }
}
