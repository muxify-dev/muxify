import SwiftUI
import WebKit
import MuxifyCore

/// A Window's Browser: a tab strip over the active Tab's toolbar and page.
struct BrowserPanel: View {
    let browser: Browser
    /// Changes of Tabs that the Environment has not taken yet.
    let waitingEdits: Int
    let environmentName: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TabStrip(browser: browser)
                if waitingEdits > 0 { WaitingEdits(count: waitingEdits, environmentName: environmentName) }
            }
            Divider()
            if let tab = browser.activeTab {
                TabContent(browser: browser, tab: tab)
                    .id(tab.id)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .background(ClickTakesFocus(browser: browser))
    }
}

/// Every click in the panel gives the Browser Focus, so a new control needs no Focus code of its own. A click on the
/// page or a field takes Focus by itself; a click on a button, the menu or the tab strip leaves it where it was.
private struct ClickTakesFocus: NSViewRepresentable {
    let browser: Browser

    func makeNSView(context: Context) -> ClickTakesFocusView {
        ClickTakesFocusView()
    }

    func updateNSView(_ view: ClickTakesFocusView, context: Context) {
        view.browser = browser
    }
}

/// Sizes itself to the panel and watches the app's mouse downs. After the click is handled, it requests Focus when
/// the window's first responder is outside the panel: the Terminal, or no view at all.
private final class ClickTakesFocusView: NSView {
    weak var browser: Browser?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
            DispatchQueue.main.async { [weak self] in
                guard let self, !panelHasFirstResponder else { return }
                browser?.focusShownTab()
            }
            return event
        }
    }

    private var panelHasFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView, responder !== window?.contentView else { return false }
        let frame = responder.convert(responder.bounds, to: nil)
        return convert(bounds, to: nil).contains(NSPoint(x: frame.midX, y: frame.midY))
    }
}

// MARK: - Tab strip

private struct WaitingEdits: View {
    let count: Int
    let environmentName: String

    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        Text(count == 1 ? "1 change waits for \(environmentName)" : "\(count) changes wait for \(environmentName)")
            .font(fontSize.font(11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: fontSize(36))
            .background(Color.primary.opacity(0.035))
            .help("Other clients get your Tabs when \(environmentName) answers.")
            .accessibilityIdentifier("browser-waiting-edits")
    }
}

private struct TabStrip: View {
    let browser: Browser

    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: BrowserTabWidth.spacing) {
                    ForEach(browser.tabs) { tab in
                        TabItem(
                            tab: tab,
                            isActive: tab.id == browser.activeTabID,
                            width: BrowserTabWidth.width(available: proxy.size.width, tabs: browser.tabs.count,
                                                         size: fontSize),
                            onSelect: {
                                browser.select(tab)
                                browser.requestFocus()
                            },
                            onClose: { browser.closeAndFocus(tab) }
                        )
                    }
                    ToolbarIconButton(systemName: "plus", help: "New Tab (⌘T)", action: browser.newTab)
                        .accessibilityIdentifier("browser-new-tab")
                }
                .padding(.horizontal, BrowserTabWidth.padding)
                // The row is at least as wide as the strip, so its empty space beyond the New Tab button is the drag
                // area's. The area is inside the scroll view, which would take its clicks in front of one behind it.
                .frame(minWidth: proxy.size.width, alignment: .leading)
                .frame(height: proxy.size.height)
                .background(WindowDragArea())
                // The scroll view reaches up under the title bar, so the strip's accessibility frame is its row: the
                // Tabs, the New Tab button and the empty space beyond, as high as the strip.
                .contentShape(.accessibility, Rectangle())
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-tab-strip")
            }
        }
        .frame(height: fontSize(36))
        .background(Color.primary.opacity(0.035))
    }
}

private struct TabItem: View {
    let tab: BrowserTab
    let isActive: Bool
    let width: CGFloat
    let onSelect: () -> Void
    let onClose: () -> Void

    @Environment(\.quickSwitchHints) private var hints
    @Environment(\.interfaceFontSize) private var fontSize
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if tab.isLoading {
                    ProgressView().controlSize(.mini)
                } else if hints[.tab(tab.id)].isEmpty, let key = hints.restKey(for: .tab(tab.id)) {
                    HintKey(target: .tab(tab.id), key: key)
                } else {
                    Image(systemName: "globe")
                        .font(fontSize.font(10))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: fontSize(14))
            Text(tab.displayTitle)
                .accessibilityIdentifier("browser-tab-title-" + tab.id.uuidString)
                .font(fontSize.font(12))
                .foregroundStyle(isActive ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(fontSize.font(8, weight: .bold))
                    .frame(width: fontSize(16), height: fontSize(16))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isActive || hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
            .accessibilityIdentifier("browser-tab-close-" + tab.id.uuidString)
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(width: width, height: fontSize(26))
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(background)
                .shadow(color: .black.opacity(isActive ? 0.08 : 0), radius: 1, y: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onTapGesture(perform: onSelect)
        .takesFirstClick()
        .onHover { hovering = $0 }
        .help(tab.hasPage ? tab.urlString : "New Tab")
        .opacity(hints[.tab(tab.id)].isEmpty ? 1 : 0.5)
        .overlay(alignment: .leading) {
            if !hints[.tab(tab.id)].isEmpty {
                HintBadge(target: .tab(tab.id), triggers: hints[.tab(tab.id)]).padding(.leading, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-tab-" + tab.id.uuidString)
    }

    private var background: Color {
        if isActive { return Color(nsColor: .controlBackgroundColor) }
        return hovering ? Color.primary.opacity(0.06) : .clear
    }
}

// MARK: - Active Tab

/// The active Tab's navigation row, omnibox and page.
private struct TabContent: View {
    let browser: Browser
    let tab: BrowserTab

    @State private var address = ""
    /// While the address field has Focus: the typed text and its Suggestions.
    @State private var edit: AddressEdit?
    @State private var ports: [Int] = []
    @State private var addressFocused = false
    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if tab.isFindShown {
                // Find in Page, between the toolbar and the page (ADR-0033).
                FindBar(finder: tab, placeholder: "Find in Page", identifier: "browser-find",
                        window: { tab.webView.window }, onClose: closeFind)
                    .padding(.horizontal, 10)
                    .frame(height: fontSize(30))
                    .background(Color.primary.opacity(0.035))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("browser-find-bar")
                Divider()
            }
            ZStack {
                WebViewHost(tab: tab)
                if !tab.hasPage { emptyState }
                if let note = tab.note { hostNote(note) }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlayPreferenceValue(AddressFieldBounds.self) { anchor in
            if let anchor, addressFocused, let edit, edit.showsList {
                GeometryReader { proxy in
                    let field = proxy[anchor]
                    SuggestionList(suggestions: edit.suggestions, selection: edit.selection, open: open)
                        .frame(width: field.width)
                        .offset(x: field.minX, y: field.maxY + 4)
                }
            }
        }
        .onAppear {
            address = tab.urlString
            scanPorts()
            consumeFocusRequest()
        }
        .onChange(of: tab.urlString) { _, newValue in
            if !addressFocused { address = newValue }
        }
        .onChange(of: addressFocused) { _, focused in
            edit = focused ? AddressEdit(url: tab.urlString) : nil
        }
        .onChange(of: address) { _, newValue in
            guard addressFocused else { return }
            var next = edit ?? AddressEdit(url: tab.urlString)
            next.textChanged(to: newValue, suggest: suggestions)
            edit = next
            if next.text != newValue { showEdit() }
        }
        .onChange(of: browser.focusRequest) { _, _ in consumeFocusRequest() }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 4) {
            ToolbarIconButton(systemName: "chevron.left", help: "Back", action: tab.goBack)
                .disabled(!tab.canGoBack)
                .accessibilityIdentifier("browser-back")
            ToolbarIconButton(systemName: "chevron.right", help: "Forward", action: tab.goForward)
                .disabled(!tab.canGoForward)
                .accessibilityIdentifier("browser-forward")
            ToolbarIconButton(
                systemName: tab.isLoading ? "xmark" : "arrow.clockwise",
                help: tab.isLoading ? "Stop" : "Reload",
                action: tab.reloadOrStop
            )
            .disabled(!tab.showsPage)
            .accessibilityIdentifier("browser-reload")

            addressField
                .padding(.horizontal, 4)

            Menu {
                Button("Open in Default Browser", action: tab.openInDefaultBrowser).disabled(!tab.showsPage)
                Button("Copy URL", action: tab.copyURL).disabled(!tab.hasPage)
                Button("Show Developer Tools", action: tab.showDeveloperTools).disabled(!tab.showsPage)
                Divider()
                Button("Close Tab") { browser.closeAndFocus(tab) }
                Button("Close Other Tabs", action: browser.closeOtherTabs).disabled(browser.tabs.count < 2)
                Button("Hide Browser") { browser.toggle(.browser) }
                    .disabled(!browser.layout.canToggle(.browser))
            } label: {
                Image(systemName: "ellipsis")
                    .font(fontSize.font(13, weight: .medium))
                    .frame(width: fontSize(ToolbarIconButton.designSide), height: fontSize(ToolbarIconButton.designSide))
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .padding(.horizontal, 10)
        .frame(height: fontSize(40))
        // The accessibility frame is the whole toolbar, not only its controls.
        .contentShape(.accessibility, Rectangle())
        .overlay(alignment: .bottom) { progressBar }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-toolbar")
    }

    private var addressField: some View {
        HStack(spacing: 6) {
            Image(systemName: addressIcon)
                .font(fontSize.font(11, weight: .medium))
                .foregroundStyle(.secondary)
            InputField(text: $address, prompt: "Search or enter URL", font: .init(size: 13), identifier: "browser-address",
                       isFocused: $addressFocused, actions: [.init("Submit", perform: submit)],
                       onSubmit: submit, onEscape: escape, onVerticalMove: moveSelection)
                .anchorPreference(key: AddressFieldBounds.self, value: .bounds) { $0 }
        }
        .padding(.horizontal, 10)
        .frame(height: fontSize(30))
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    addressFocused ? Color.accentColor : Color.primary.opacity(0.14),
                    lineWidth: addressFocused ? 2 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { addressFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-address-field")
    }

    private var addressIcon: String {
        if addressFocused || !tab.hasPage { return "magnifyingglass" }
        return tab.urlString.hasPrefix("https://") ? "lock.fill" : "globe"
    }

    @ViewBuilder
    private var progressBar: some View {
        if tab.isLoading {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: max(8, proxy.size.width * tab.progress), height: 2)
                    .animation(.easeOut(duration: 0.2), value: tab.progress)
            }
            .frame(height: 2)
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "globe")
                .font(fontSize.font(34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Search or enter a URL")
                .font(fontSize.font(15, weight: .medium))
                .foregroundStyle(.secondary)
            if !ports.isEmpty {
                VStack(spacing: 8) {
                    Text("Listening in this tmux window")
                        .font(fontSize.font(11))
                        .foregroundStyle(.tertiary)
                    HStack(spacing: 8) {
                        ForEach(ports.prefix(6), id: \.self) { port in
                            // Concatenate, so the port isn't locale-formatted ("61.890").
                            Button("localhost:" + String(port)) {
                                tab.open("http://localhost:\(port)")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(fontSize.systemControlSize(at: .small))
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func hostNote(_ note: HostNote) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "network.slash")
                .font(fontSize.font(30, weight: .light))
                .foregroundStyle(.tertiary)
            Text(note.title)
                .font(fontSize.font(15, weight: .medium))
                .foregroundStyle(.secondary)
            Text(HostNote.advice)
                .font(fontSize.font(12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("browser-host-note")
    }

    // MARK: - Actions

    private func submit() {
        switch edit?.target ?? .text(address) {
        case .suggestion(let suggestion): open(suggestion)
        case .text(let text):
            edit = nil
            tab.open(text)
            focusPage()
        }
    }

    /// An open Tab is shown, not loaded again. Every other Suggestion loads in this Tab as a typed visit.
    private func open(_ suggestion: Suggestion) {
        edit = nil
        if case .tab(let id, _, _) = suggestion, let other = browser.tabs.first(where: { $0.id == id }) {
            address = tab.urlString
            browser.jumpTo(other)
            return
        }
        guard let url = URL(string: suggestion.url) else { return }
        tab.load(url, typed: true)
        focusPage()
    }

    /// ↓ and ↑, or ⌃N and ⌃P, select a Suggestion while the list shows.
    private func moveSelection(_ step: Int) -> Bool {
        guard var next = edit, next.move(step) else { return false }
        edit = next
        showEdit()
        return true
    }

    /// ⎋ closes the list first, then gives back the Tab's URL.
    private func escape() {
        if var next = edit, next.escape() {
            edit = next
            return
        }
        address = tab.urlString
        focusPage()
    }

    /// Shows the edit's text in the field, with the Inline completion selected, so that typing goes on over it.
    private func showEdit() {
        guard let edit else { return }
        address = edit.text
        let selection = edit.completion ?? NSRange(location: edit.text.utf16.count, length: 0)
        DispatchQueue.main.async {
            guard addressFocused, let editor = tab.webView.window?.firstResponder as? NSTextView else { return }
            if editor.string != edit.text { editor.string = edit.text }
            editor.setSelectedRange(selection)
        }
    }

    private func suggestions(for query: String) -> [Suggestion] {
        let tabs = browser.tabs.filter { $0.id != tab.id && $0.hasPage }
            .map { LiveRows.OpenTab(id: $0.id, url: $0.urlString, title: $0.title) }
        return browser.history.suggestions(for: query, live: LiveRows(tabs: tabs, ports: ports), activeTopic: browser.topicID())
    }

    /// Only explicit requests (opening the panel, ⌘L, Maximize, Focus Browser)
    /// take Focus; merely switching tmux windows keeps it in the Terminal.
    private func consumeFocusRequest() {
        guard let request = browser.focusRequest else { return }
        browser.focusRequest = nil
        switch request {
        case .addressBar:
            tab.cancelWaitingPageFocus()
            DispatchQueue.main.async { addressFocused = true }
        case .page: focusPage()
        }
    }

    private func closeFind() {
        tab.closeFind()
        focusPage()
    }

    private func focusPage() {
        addressFocused = false
        DispatchQueue.main.async { tab.focusPage() }
    }

    private func scanPorts() {
        guard browser.host == nil else { return }
        DevServerScanner.scan(windowID: browser.windowID) { ports = $0 }
    }
}

private struct AddressFieldBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// The Suggestions under the address field. A click opens one; the list never takes Focus from the field.
private struct SuggestionList: View {
    let suggestions: [Suggestion]
    let selection: Int?
    let open: (Suggestion) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                Button { open(suggestion) } label: {
                    SuggestionRow(suggestion: suggestion, isSelected: index == selection)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityIdentifier("browser-suggestion-\(index)")
                .accessibilityLabel(suggestion.display)
                .accessibilityValue(suggestion.url)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-suggestions")
    }
}

private struct SuggestionRow: View {
    let suggestion: Suggestion
    let isSelected: Bool

    @Environment(\.interfaceFontSize) private var fontSize

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(fontSize.font(11, weight: .medium))
                .foregroundStyle(isSelected ? .white : .secondary)
                .frame(width: fontSize(16))
            Text(suggestion.title.isEmpty ? suggestion.display : suggestion.title)
                .font(fontSize.font(13))
                .foregroundStyle(isSelected ? .white : .primary)
                .lineLimit(1)
            if !suggestion.title.isEmpty, !isSearch {
                Text(suggestion.display)
                    .font(fontSize.font(12))
                    .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: fontSize(26))
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor : .clear)
        )
        .contentShape(Rectangle())
    }

    private var isSearch: Bool {
        if case .search = suggestion { return true }
        return false
    }

    private var icon: String {
        switch suggestion {
        case .page: "clock"
        case .prefix: "globe"
        case .tab: "square.on.square"
        case .devServer: "server.rack"
        case .search: "magnifyingglass"
        }
    }
}

/// Hosts a Tab's long-lived page and any docked inspector. Their shared parent
/// is re-parented rather than recreated, so both survive switching Tabs and Windows.
private struct WebViewHost: NSViewRepresentable {
    let tab: BrowserTab

    func makeNSView(context: Context) -> PageHostView {
        let container = PageHostView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: PageHostView, context: Context) {
        attach(to: container)
    }

    private func attach(to container: PageHostView) {
        container.tab = tab
        let pageView = tab.pageView
        guard pageView.superview !== container else { return }
        pageView.removeFromSuperview()
        pageView.frame = container.bounds
        pageView.autoresizingMask = [.width, .height]
        container.addSubview(pageView)
        if container.window != nil { tab.pageEnteredWindow() }
    }
}

/// Tells the Tab when its page comes into a window, so a Focus that waited for the page completes.
private final class PageHostView: NSView {
    weak var tab: BrowserTab?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { tab?.pageEnteredWindow() }
    }
}
