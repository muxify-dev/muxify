import AppKit
import MuxifyCore
import SwiftUI

/// Muxify's one single-line text field: an AppKit `NSTextField`, or an `NSSecureTextField`, in SwiftUI (ADR 0126).
/// A SwiftUI `TextField` reads its height from a cache of line heights that SwiftUI keys by a font's address, and a freed
/// large font can give a new small font its height. AppKit measures this field from the `NSFont` it holds.
///
/// Focus goes through `isFocused` as through `@FocusState`: the field takes or gives up Focus when the caller changes the
/// value, and writes the value back when the window gives Focus to it or away from it.
struct InputField: View {
    @Binding var text: String
    var prompt = ""
    /// A colour for the prompt, such as `.secondaryLabelColor` in a field with no bezel; the system placeholder colour if nil.
    var promptColor: NSColor?
    var font: Font
    var style: Style = .plain
    var isSecure = false
    var identifier: String?
    var label: String?
    var isFocused: Binding<Bool>?
    /// Named accessibility actions, which the e2e checks perform in place of keys.
    var actions: [Action] = []
    /// ↩.
    var onSubmit: (() -> Void)?
    /// ⎋. Without it, ⎋ goes on up the responder chain, and the field shows no completions.
    var onEscape: (() -> Void)?
    /// ↓ (1) and ↑ (−1), and ⌃N and ⌃P, which AppKit sends as the same commands. True when the step was taken.
    var onVerticalMove: ((Int) -> Bool)?
    /// ⇥, for a field whose next field is SwiftUI's: AppKit's key view loop does not reach it.
    var onTab: (() -> Void)?

    enum Style {
        /// No bezel, no background and no focus ring: the caller draws the field's box.
        case plain
        /// The system's rounded bezel.
        case rounded
    }

    /// A system font at a design size, which the field scales by the App Window's Interface font size (ADR 0068).
    struct Font: Equatable {
        var size: CGFloat
        var weight: NSFont.Weight = .regular
        var monospaced = false

        func nsFont(_ interfaceFontSize: InterfaceFontSize) -> NSFont {
            let points = interfaceFontSize(size)
            return monospaced ? .monospacedSystemFont(ofSize: points, weight: weight) : .systemFont(ofSize: points, weight: weight)
        }
    }

    struct Action {
        let name: String
        let perform: () -> Void

        init(_ name: String, perform: @escaping () -> Void) {
            self.name = name
            self.perform = perform
        }
    }

    var body: some View {
        // A secure field is another AppKit class, so a change of `isSecure` makes a new field.
        Representable(field: self).id(isSecure)
    }

    private struct Representable: NSViewRepresentable {
        let field: InputField

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeNSView(context: Context) -> NSTextField {
            let view: NSTextField & InputFieldView = field.isSecure ? SecureInputFieldView() : PlainInputFieldView()
            view.lineBreakMode = .byClipping
            view.usesSingleLineMode = true
            view.cell?.wraps = false
            view.cell?.isScrollable = true
            view.isAutomaticTextCompletionEnabled = false
            view.setContentHuggingPriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.delegate = context.coordinator
            view.onWindow = { [weak coordinator = context.coordinator] window in coordinator?.observe(window) }
            context.coordinator.field = view
            return view
        }

        func updateNSView(_ view: NSTextField, context: Context) {
            let coordinator = context.coordinator
            coordinator.configuration = field
            let environment = context.environment

            switch field.style {
            case .plain:
                view.isBezeled = false
                view.isBordered = false
                view.drawsBackground = false
                view.focusRingType = .none
            case .rounded:
                view.isBezeled = true
                view.bezelStyle = .roundedBezel
                view.drawsBackground = true
                view.focusRingType = .default
            }
            view.controlSize = NSControl.ControlSize(environment.controlSize)
            // A view that sets its own colour scheme, as the palette does over its glass, gives the field that appearance.
            // Else the field keeps the window's, with its high-contrast and vibrant variants.
            let isDark = environment.colorScheme == .dark
            let inherited = (view.superview ?? view).effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let appearance = isDark == inherited && view.appearance == nil ? nil : NSAppearance(named: isDark ? .darkAqua : .aqua)
            if view.appearance?.name != appearance?.name { view.appearance = appearance }

            let font = field.font.nsFont(environment.interfaceFontSize)
            if view.font != font {
                view.font = font
                view.invalidateIntrinsicContentSize()
            }
            let prompt = Coordinator.Prompt(text: field.prompt, font: font, color: field.promptColor)
            if coordinator.prompt != prompt {
                coordinator.prompt = prompt
                view.placeholderAttributedString = NSAttributedString(string: field.prompt, attributes: [
                    .font: font, .foregroundColor: field.promptColor ?? .placeholderTextColor,
                ])
            }
            // While an input method composes, the field's text has the marked text, and a write would end the composing.
            let isComposing = (view.currentEditor() as? NSTextView)?.hasMarkedText() == true
            if !isComposing, view.stringValue != field.text { view.stringValue = field.text }

            // The accessibility element of a text field is its cell, which the e2e checks find by its identifier. A field
            // with no label of its own is named by its prompt, as a SwiftUI field is by its title.
            view.cell?.setAccessibilityIdentifier(field.identifier)
            view.cell?.setAccessibilityLabel(field.label ?? (field.prompt.isEmpty ? nil : field.prompt))
            (view as? InputFieldView)?.namedActions = field.actions.isEmpty ? nil : field.actions.map { action in
                NSAccessibilityCustomAction(name: action.name) {
                    action.perform()
                    return true
                }
            }

            if let wanted = field.isFocused?.wrappedValue { coordinator.request(wanted) }
        }

        static func dismantleNSView(_ view: NSTextField, coordinator: Coordinator) {
            coordinator.dismantle()
        }

        /// AppKit's height for the font and bezel, and the width SwiftUI offers.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NSTextField, context: Context) -> CGSize? {
            let natural = view.intrinsicContentSize
            let width = proposal.width ?? (natural.width == NSView.noIntrinsicMetric ? 100 : natural.width)
            return CGSize(width: width, height: natural.height)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        weak var field: NSTextField?
        var configuration: InputField?
        /// The caller's value as the field last read or wrote it. Only a change of it moves Focus, as with `@FocusState`:
        /// a value that is stale for a turn, before `report` writes the new one, moves nothing.
        private var callerValue = false
        /// Whether the field is to have Focus.
        private var requested = false
        /// Whether the field has Focus, as last seen in the window.
        private var focus = false
        var prompt: Prompt?
        private var observation: NSKeyValueObservation?

        struct Prompt: Equatable {
            let text: String
            let font: NSFont
            let color: NSColor?
        }

        private var hasFocus: Bool {
            guard let field, let editor = field.currentEditor() else { return false }
            return field.window?.firstResponder === editor
        }

        func request(_ wanted: Bool) {
            guard wanted != callerValue else { return }
            callerValue = wanted
            requested = wanted
            applyFocus()
        }

        /// Follows the window's first responder, so that a click, ⇥ or another view taking Focus reaches the caller.
        func observe(_ window: NSWindow?) {
            observation = window?.observe(\.firstResponder) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.firstResponderChanged() }
            }
            if window != nil { applyFocus() }
        }

        /// Takes or gives up Focus a turn later, as SwiftUI's own focus does, so a view that is still being made gets it.
        func applyFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let field, let window = field.window, requested != hasFocus else { return }
                if requested {
                    // A field that cannot take Focus says so, or the caller's true would stay and a new request be lost.
                    if !window.makeFirstResponder(field) { report(false) }
                } else {
                    window.makeFirstResponder(nil)
                }
            }
        }

        /// A field that goes takes its Focus with it, as `@FocusState` does: the caller's value is false, so setting it
        /// to true again focuses the next field.
        func dismantle() {
            observation = nil
            guard focus else { return }
            report(false)
        }

        private func firstResponderChanged() {
            let now = hasFocus
            guard now != focus else { return }
            report(now)
        }

        private func report(_ now: Bool) {
            focus = now
            requested = now
            // The window changes its first responder inside SwiftUI's update too, as when a view goes; a turn later
            // the caller's state takes the value that is true then.
            // The binding goes with the closure: after `dismantle` the coordinator can be gone before the turn.
            guard let binding = configuration?.isFocused else { return }
            DispatchQueue.main.async { [weak self] in
                let value = self?.requested ?? now
                self?.callerValue = value
                if binding.wrappedValue != value { binding.wrappedValue = value }
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field, let configuration, configuration.text != field.stringValue else { return }
            configuration.$text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let configuration, !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                guard let onSubmit = configuration.onSubmit else { return false }
                onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if let onEscape = configuration.onEscape {
                    onEscape()
                } else {
                    // A field editor's own ⎋ opens a list of completions.
                    control.nextResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
                }
                return true
            case #selector(NSResponder.moveDown(_:)):
                return configuration.onVerticalMove?(1) ?? false
            case #selector(NSResponder.moveUp(_:)):
                return configuration.onVerticalMove?(-1) ?? false
            case #selector(NSResponder.insertTab(_:)):
                guard let onTab = configuration.onTab else { return false }
                onTab()
                return true
            default:
                return false
            }
        }
    }
}

/// What the two AppKit field classes add: they say when they join or leave a window, so the coordinator can watch its Focus,
/// and they hold the named accessibility actions, which their cells give to an accessibility client.
@MainActor private protocol InputFieldView: AnyObject {
    var onWindow: ((NSWindow?) -> Void)? { get set }
    var namedActions: [NSAccessibilityCustomAction]? { get set }
}

private final class PlainInputFieldView: NSTextField, InputFieldView {
    var onWindow: ((NSWindow?) -> Void)?
    var namedActions: [NSAccessibilityCustomAction]?

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { namedActions }

    /// A text field's accessibility element is its cell, and a cell keeps no custom actions that are set on it.
    final class Cell: NSTextFieldCell {
        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            (controlView as? InputFieldView)?.namedActions
        }
    }
}

private final class SecureInputFieldView: NSSecureTextField, InputFieldView {
    var onWindow: ((NSWindow?) -> Void)?
    var namedActions: [NSAccessibilityCustomAction]?

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { namedActions }

    /// As `PlainInputFieldView.Cell`.
    final class Cell: NSSecureTextFieldCell {
        override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
            (controlView as? InputFieldView)?.namedActions
        }
    }
}

private extension NSControl.ControlSize {
    init(_ size: ControlSize) {
        switch size {
        case .mini: self = .mini
        case .small: self = .small
        case .large: self = .large
        case .extraLarge:
            if #available(macOS 26.0, *) { self = .extraLarge } else { self = .large }
        default: self = .regular
        }
    }
}
