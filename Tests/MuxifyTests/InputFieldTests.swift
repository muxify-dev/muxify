import AppKit
import ObjectiveC
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// The shared text field (ADR 0126), in a hidden window: its height is AppKit's for its font whatever SwiftUI's cache of
/// line heights says, and Focus, typing, ↩ and ⎋ reach the caller.
@MainActor
final class InputFieldTests: XCTestCase {
    private var window: NSWindow!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        // A hidden, disposable window; never launch Muxify or attach to tmux.
        window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 120), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() {
        window.contentView = nil
        window = nil
        super.tearDown()
    }

    /// SwiftUI keys its cache of line heights by a font's address. When a large font is freed, a new small font can get its
    /// address and its line height. The cache's answer is made stale here, as a freed 36-point font leaves it.
    func testABorderedFieldKeepsAppKitsHeightWhenSwiftUIsLineHeightIsStale() {
        let font = NSFont.systemFont(ofSize: 11)
        let reference = NSTextField()
        reference.bezelStyle = .roundedBezel
        reference.font = font
        let appKitHeight = reference.intrinsicContentSize.height

        let swiftUIHeight = withStaleLineHeight {
            height(of: TextField("Find", text: .constant("")).textFieldStyle(.roundedBorder).font(.system(size: 11)))
        }
        XCTAssertGreaterThan(swiftUIHeight, appKitHeight + 10, "the stale line height did not reach SwiftUI's field")

        let fieldHeight = withStaleLineHeight {
            height(of: InputField(text: .constant(""), prompt: "Find", font: .init(size: 11), style: .rounded))
        }
        XCTAssertEqual(fieldHeight, appKitHeight)
    }

    func testFocusTypingAndTheFieldsKeysReachTheCaller() throws {
        let model = Model()
        host(Harness(model: model))
        let field = try XCTUnwrap(fields(in: window.contentView!).first)

        model.focused = true
        eventually("the field did not take Focus") { field.currentEditor() != nil && self.window.firstResponder === field.currentEditor() }
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)

        editor.insertText("main", replacementRange: editor.selectedRange())
        XCTAssertEqual(model.text, "main")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.submits, 1)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(model.escapes, 1)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(model.tabs, 1)
        XCTAssertTrue(window.firstResponder === editor, "↩, ⎋ and a handled ⇥ keep Focus in the field")

        window.makeFirstResponder(nil)
        eventually("the caller did not hear that Focus left") { !model.focused }

        model.focused = true
        eventually("the field did not take Focus again") { self.window.firstResponder === field.currentEditor() }
        model.focused = false
        eventually("the field did not give up Focus") { field.currentEditor() == nil }
    }

    func testTheTextFromTheCallerShowsInTheField() throws {
        let model = Model()
        host(Harness(model: model))
        let field = try XCTUnwrap(fields(in: window.contentView!).first)
        model.text = "origin"
        eventually("the field did not show the caller's text") { field.stringValue == "origin" }
    }

    // MARK: Helpers

    @Observable fileprivate final class Model {
        var text = ""
        var focused = false
        var submits = 0
        var escapes = 0
        var tabs = 0
    }

    fileprivate struct Harness: View {
        @Bindable var model: Model

        var body: some View {
            InputField(text: $model.text, font: .init(size: 13), identifier: "input", isFocused: $model.focused,
                       onSubmit: { model.submits += 1 }, onEscape: { model.escapes += 1 },
                       onTab: { model.tabs += 1 })
                .frame(width: 300)
        }
    }

    private func host(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 400, height: 120))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 120)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        waitForTheMainQueue()
        host.layoutSubtreeIfNeeded()
    }

    private func height(of view: some View) -> CGFloat {
        host(view)
        return fields(in: window.contentView!).first?.frame.height ?? 0
    }

    private func fields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
    }

    /// Runs `body` while a line height that SwiftUI asks for is a 36-point font's, as a stale entry of its cache gives it.
    /// Only SwiftUI's `lineHeight` path asks through this method; AppKit's own measuring does not.
    private func withStaleLineHeight<T>(_ body: () -> T) -> T {
        let selector = #selector(NSLayoutManager.defaultLineHeight(for:))
        guard let method = class_getInstanceMethod(NSLayoutManager.self, selector) else { return body() }
        typealias LineHeight = @convention(c) (NSObject, Selector, NSFont) -> CGFloat
        let original = method_getImplementation(method)
        let call = unsafeBitCast(original, to: LineHeight.self)
        let stale: @convention(block) (NSObject, NSFont) -> CGFloat = { manager, font in
            let height = call(manager, selector, font)
            return Thread.callStackSymbols.joined().contains("lineHeight") ? 43 : height
        }
        method_setImplementation(method, imp_implementationWithBlock(stale))
        defer { method_setImplementation(method, original) }
        return body()
    }
}
