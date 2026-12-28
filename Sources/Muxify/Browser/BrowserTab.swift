import AppKit
import MuxifyCore
import Observation
import WebKit

/// One Tab in a Window's Browser: a page with its own history. The
/// WKWebView is created the first time the Tab is shown, so Tabs restored
/// from tmux cost nothing until you look at them.
@Observable
final class BrowserTab: NSObject, Identifiable {
    /// The same on every client of the Window (ADR 0148).
    private(set) var id: UUID

    private(set) var urlString: String
    private(set) var title = ""
    private var pageCanGoBack = false
    private var pageCanGoForward = false
    private(set) var isLoading = false
    private(set) var progress: Double = 0

    /// Find in Page. Kept while the Tab lives; tmux does not store it.
    private(set) var isFindShown = false
    var findQuery = "" {
        didSet { if findQuery != oldValue { find(step: 0) } }
    }
    private(set) var findStatus = FindStatus.idle
    var findFieldFocusRequested = false
    var findFieldHasFocus = false

    /// The Tab's last load ended with no page, and no earlier page shows.
    private(set) var didNotLoad = false

    /// Whether the Tab has an address.
    var hasPage: Bool { !urlString.isEmpty }

    /// The Host of the Tab's Window. Nil for a Window of this Mac.
    let host: String?

    /// What the Browser shows in place of a page that only the Host can load, such as its `localhost`. This Mac would load
    /// its own page from that address, so the Tab loads nothing. The page before it stays behind the note, for Back.
    var note: HostNote? {
        host.flatMap { host in TabURL.nameOnItsMachine(urlString).map { HostNote(page: $0, host: host) } }
    }

    /// Whether the Tab shows (or will show, once loaded) a page.
    var showsPage: Bool { hasPage && note == nil }

    var canGoBack: Bool { note == nil ? pageCanGoBack : loadedWebView?.url != nil }
    var canGoForward: Bool { note == nil && pageCanGoForward }

    var displayTitle: String {
        if !title.isEmpty { return title }
        if let host = URL(string: urlString)?.host { return host }
        return urlString.isEmpty ? "New Tab" : urlString
    }

    /// target=_blank links, window.open and ⌘-clicked links ask for a new Tab.
    @ObservationIgnored var onOpenInNewTab: ((URL) -> Void)?
    /// The Tab's URL changed (for persisting the Browser).
    @ObservationIgnored var onURLChange: (() -> Void)?
    /// The current URL was copied, for the App Window's confirmation pill.
    @ObservationIgnored var onCopyURL: ((String) -> Void)?
    /// A main-frame load that Browser History records finished, with its URL and title.
    @ObservationIgnored var onVisit: ((URL, String, HistoryVisit) -> Void)?
    /// The page changed its title. It carries the URL of the last recorded visit, when there is one.
    @ObservationIgnored var onTitleChange: ((String?, String) -> Void)?
    /// The Browser commands that run on this Tab now (ADR 0058). While one runs, a popup loads in this Tab.
    @ObservationIgnored var agentCommands = 0
    /// A page Focus asked for while the page was not in a window. A Browser that Focus Browser brings back shows its
    /// page a layout later, so the page takes Focus when it comes into the window, not never.
    @ObservationIgnored private var pageFocusWaits = false
    /// When a main-frame navigation last started, committed, finished or failed. A Browser command waits for a
    /// time without one, because a page can go on to another page with JavaScript after its load.
    @ObservationIgnored private(set) var navigationActivity = Date.distantPast
    /// The clock of `navigationActivity` and of the waits for the page (BrowserAgentPage).
    @ObservationIgnored let scheduler: any Scheduler

    @ObservationIgnored private var loadedWebView: WKWebView?
    @ObservationIgnored private var loadedPageView: NSView?
    @ObservationIgnored private var pendingURL: URL?
    /// A reopened Tab's history, restored in place of `pendingURL` when the web view is made.
    @ObservationIgnored private var pendingInteractionState: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var finder: PageFinder?
    @ObservationIgnored private var historyLoads = HistoryLoads()
    /// The URL of the document whose load was last recorded, until another document commits.
    @ObservationIgnored private var visitedURL: String?

    /// Every loaded page's web view, for the Diagnostics `webkit` group.
    private static let loadedWebViews = NSHashTable<WKWebView>.weakObjects()

    /// The WebContent process of each loaded page that has one. A page can have more processes than the one named.
    static func webProcesses() -> [pid_t] {
        loadedWebViews.allObjects.compactMap(BrowserDeveloperTools.webProcessIdentifier(of:))
    }

    private static let configuration: WKWebViewConfiguration = {
        // Pages here take code and formulas, which curly quotes and long dashes break. Without its own key, WebKit
        // follows the system's Smart Quotes setting. A registered default is not written to disk, so a value the
        // user saves still wins. WebKit reads these keys once, before the first web view.
        UserDefaults.standard.register(defaults: [
            "WebAutomaticQuoteSubstitutionEnabled": false,
            "WebAutomaticDashSubstitutionEnabled": false,
        ])
        let config = WKWebViewConfiguration()
        // One persistent profile shared by every Tab, like a normal browser.
        config.websiteDataStore = .default()
        // Without a Safari token some sites serve degraded "unsupported browser" pages.
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.isElementFullscreenEnabled = true
        BrowserDeveloperTools.enable(in: config.preferences)
        config.userContentController = BrowserPageScripts.userContentController
        #if DEBUG
        // A verify run keeps many App Windows in the background, and they cover each other. WebKit suspends the
        // page of a covered web view, so its timers stop and a check waits for a page that does not run.
        if TestDriver.isRunning { config.preferences.inactiveSchedulingPolicy = .none }
        #endif
        return config
    }()

    /// A `restored` Tab shows a page that the user loaded before, so its first load is not a new visit. It keeps the
    /// `title` that tmux stored until its page loads.
    init(id: UUID = UUID(), url: URL?, title: String = "", host: String? = nil, interactionState: Any? = nil, restored: Bool = false,
         scheduler: any Scheduler = SystemScheduler.shared) {
        self.id = id
        self.scheduler = scheduler
        self.host = host
        self.title = title
        pendingURL = url
        pendingInteractionState = interactionState
        urlString = url?.absoluteString ?? ""
        super.init()
        if restored { historyLoads.next = .skipped }
    }

    /// Gives the page Focus now, or as soon as it is in a window.
    func focusPage() {
        guard let window = webView.window else {
            pageFocusWaits = true
            return
        }
        pageFocusWaits = false
        guard window.makeFirstResponder(webView) else { return }
        BrowserPageScripts.focusMainPart(of: webView)
    }

    /// Called when the page comes into a window: completes a Focus that waited for it.
    func pageEnteredWindow() {
        if pageFocusWaits { focusPage() }
    }

    /// A Focus request for something else, such as the address field, ends one that waited for the page.
    func cancelWaitingPageFocus() {
        pageFocusWaits = false
    }

    var webView: WKWebView {
        if let loadedWebView { return loadedWebView }
        let webView = WKWebView(frame: .zero, configuration: Self.configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        Self.setDrawsBackground(false, in: webView)
        #if DEBUG
        if TestDriver.isRunning { Self.keepVisibleBehindOtherWindows(webView) }
        #endif
        webView.navigationDelegate = self
        webView.uiDelegate = self
        loadedWebView = webView
        Self.loadedWebViews.add(webView)
        let finder = PageFinder(webView: webView)
        self.finder = finder
        BrowserPageScripts.register(webView, finder: finder)
        observe(webView)
        if let pendingInteractionState {
            self.pendingInteractionState = nil
            pendingURL = nil
            navigationActivity = scheduler.now
            webView.interactionState = pendingInteractionState
        } else if let pendingURL {
            self.pendingURL = nil
            navigationActivity = scheduler.now
            start(pendingURL, in: webView)
        }
        return webView
    }

    #if DEBUG
    /// A verify run keeps its App Windows behind the user's windows. WebKit then reports every page hidden and
    /// runs its timers at most once a second, so a check waits seconds for a page's timer. Without occlusion
    /// detection, WebKit counts a page in a window on screen as visible, covered or not.
    private static func keepVisibleBehindOtherWindows(_ webView: WKWebView) {
        let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        guard webView.responds(to: selector) else { return }
        // The setter takes a BOOL, not an object, so NSObject.perform is not safe here.
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(webView.method(for: selector), to: Setter.self)(webView, selector, false)
    }
    #endif

    /// Whether the page draws its own background. WebKit paints a white canvas from a page's commit to its first
    /// layout, also in dark appearance. Until the first load of the web view ends, it draws nothing, so the
    /// Browser's background shows through and a new page does not flash white.
    var drawsPageBackground: Bool {
        (loadedWebView?.value(forKey: "drawsBackground") as? Bool) ?? false
    }

    /// `drawsBackground` is a private key of WKWebView on the Mac. Without it, the web view keeps drawing, as before.
    private static func setDrawsBackground(_ draws: Bool, in webView: WKWebView) {
        guard webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) else { return }
        webView.setValue(draws, forKey: "drawsBackground")
    }

    /// The first load that ends with a page in the web view: from now on the page draws its own background.
    private func pageLoaded(in webView: WKWebView) {
        if !drawsPageBackground { Self.setDrawsBackground(true, in: webView) }
    }

    /// The back and forward list and scroll position, for Reopen Closed Tab.
    /// Nil for a Tab whose page was never shown, which has only its URL.
    var interactionState: Any? {
        loadedWebView?.interactionState ?? pendingInteractionState
    }

    /// WebKit docks its inspector as a sibling of the page. Keep their parent
    /// alive with the Tab, so switching Tabs or Windows moves both together.
    var pageView: NSView {
        if let loadedPageView { return loadedPageView }
        let webView = webView
        let container = PageView(page: webView)
        webView.frame = container.bounds
        container.addSubview(webView)
        loadedPageView = container
        return container
    }

    /// Stops the page and releases its web content.
    func close() {
        if let loadedWebView { BrowserDeveloperTools.close(for: loadedWebView) }
        loadedWebView?.stopLoading()
        loadedWebView?.removeFromSuperview()
        loadedPageView?.removeFromSuperview()
        loadedPageView = nil
        loadedWebView = nil
        observations = []
    }

    private func observe(_ webView: WKWebView) {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                self?.update { tab in
                    guard tab.note == nil, let url = webView.url?.absoluteString, url != tab.urlString else { return }
                    tab.urlString = url
                    tab.onURLChange?()
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                self?.update { tab in
                    guard tab.note == nil else { return }
                    tab.title = webView.title ?? ""
                    tab.onTitleChange?(tab.visitedURL, tab.title)
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                self?.update { $0.pageCanGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                self?.update { $0.pageCanGoForward = webView.canGoForward }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                self?.update { $0.isLoading = webView.isLoading }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                self?.update { $0.progress = webView.estimatedProgress }
            },
        ]
    }

    private func update(_ change: @escaping (BrowserTab) -> Void) {
        if Thread.isMainThread {
            change(self)
        } else {
            DispatchQueue.main.async { [weak self] in self.map(change) }
        }
    }

    // MARK: - Navigation

    /// Loads whatever the user typed: a URL, a bare host, or a search query.
    func open(_ input: String) {
        guard let url = Omnibox.url(for: input) else { return }
        load(url, typed: true)
    }

    /// `typed` for a load from the address field or a Suggestion, which Browser History weighs more than a link.
    func load(_ url: URL, typed: Bool = false) {
        historyLoads.next = typed ? .typed : nil
        let changed = url.absoluteString != urlString
        urlString = url.absoluteString
        navigationActivity = scheduler.now
        if note != nil {
            historyLoads.next = nil
            if changed { title = "" }
        }
        if let loadedWebView {
            start(url, in: loadedWebView)
        } else {
            pendingURL = url
            pendingInteractionState = nil
        }
        if changed { onURLChange?() }
    }

    /// Takes the page that another client gave the Tab. A page that shows here stays, because the user may be reading it.
    func follow(_ tab: WindowTab) {
        guard loadedWebView == nil || didNotLoad || !showsPage else { return }
        if title != tab.title { title = tab.title }
        guard tab.url != "about:blank", tab.url != urlString, let url = URL(string: tab.url) else { return }
        historyLoads.next = .skipped
        urlString = tab.url
        pendingInteractionState = nil
        if let loadedWebView {
            didNotLoad = false
            start(url, in: loadedWebView)
        } else {
            pendingURL = url
        }
    }

    /// Becomes the shared Tab that has this Tab's page.
    func take(id: UUID) { self.id = id }

    private func start(_ url: URL, in webView: WKWebView) {
        if note != nil {
            webView.stopLoading()
        } else if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    func goBack() {
        guard note != nil else {
            loadedWebView?.goBack()
            return
        }
        guard let loadedWebView, let url = loadedWebView.url else { return }
        urlString = url.absoluteString
        title = loadedWebView.title ?? ""
        onURLChange?()
    }

    func goForward() { loadedWebView?.goForward() }

    /// A Tab whose first load failed has no page in its history, and
    /// WKWebView's reload does nothing then: load the Tab's URL again.
    func reloadOrStop() {
        guard showsPage, let loadedWebView else { return }
        if loadedWebView.isLoading {
            loadedWebView.stopLoading()
        } else if loadedWebView.backForwardList.currentItem == nil, let url = URL(string: urlString) {
            load(url)
        } else {
            loadedWebView.reload()
        }
    }

    func openInDefaultBrowser() {
        guard let url = URL(string: urlString), showsPage else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens (or focuses) this Tab's inspector without loading a second page.
    @MainActor func showDeveloperTools() {
        guard showsPage else { return }
        let webView = webView
        guard BrowserDeveloperTools.enable(in: webView.configuration.preferences),
              BrowserDeveloperTools.show(for: webView) else {
            let text = "This version of WebKit does not support opening Developer Tools in Muxify. You can inspect this Tab from Safari’s Develop menu instead."
            guard let window = webView.window else {
                ModalAlert.show(ModalAlert.Request(title: "Developer Tools Unavailable", text: text))
                return
            }
            let alert = NSAlert()
            alert.messageText = "Developer Tools Unavailable"
            alert.informativeText = text
            alert.alertStyle = .warning
            alert.beginSheetModal(for: window)
            return
        }
    }

    func copyURL() {
        copyURL(to: .general)
    }

    // MARK: - Find in Page

    func showFind() {
        guard showsPage else { return }
        isFindShown = true
        findFieldFocusRequested = true
        if !findQuery.isEmpty { find(step: 0) }
    }

    func findNext() { stepFind(1) }
    func findPrevious() { stepFind(-1) }

    private func stepFind(_ step: Int) {
        if findQuery.isEmpty { showFind() } else { find(step: step) }
    }

    @MainActor func closeFind() {
        isFindShown = false
        findFieldHasFocus = false
        finder?.clear()
    }

    private func find(step: Int) {
        guard let finder, showsPage else { return }
        let query = findQuery
        Task { @MainActor in
            if let status = await finder.find(query, step: step) { findStatus = status }
        }
    }

    func copyURL(to pasteboard: NSPasteboard) {
        guard hasPage else { return }
        pasteboard.clearContents()
        if pasteboard.setString(urlString, forType: .string) { onCopyURL?(urlString) }
    }
}

extension BrowserTab: Finder {}

extension BrowserTab: WKNavigationDelegate, WKUIDelegate {
    /// target=_blank links and window.open become a new Tab. During a Browser command they load in this Tab, so
    /// the Agent's next command finds the page and the user's focus stays where it is.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard navigationAction.targetFrame == nil, let url = navigationAction.request.url else { return nil }
        if agentCommands > 0 {
            webView.load(navigationAction.request)
        } else {
            onOpenInNewTab?(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationActivity = scheduler.now
        historyLoads.start(navigation.map(ObjectIdentifier.init))
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationActivity = scheduler.now
        didNotLoad = false
        visitedURL = nil
        finder?.reset()
        findStatus = .idle
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationActivity = scheduler.now
        pageLoaded(in: webView)
        guard let visit = historyLoads.finish(navigation.map(ObjectIdentifier.init), byAgent: agentCommands > 0), let url = webView.url else { return }
        visitedURL = url.absoluteString
        onVisit?(url, webView.title ?? "", visit)
    }

    /// The page committed, so it is there even when its load stops early.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationActivity = scheduler.now
        pageLoaded(in: webView)
        historyLoads.fail(navigation.map(ObjectIdentifier.init))
        Diagnostics.report("browser failed \(webView.url?.absoluteString ?? "-"): \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationActivity = scheduler.now
        historyLoads.fail(navigation.map(ObjectIdentifier.init))
        // A load that another load replaced is cancelled, and that other one tells how it ends.
        didNotLoad = webView.backForwardList.currentItem == nil && (error as? URLError)?.code != .cancelled
        Diagnostics.report("browser failed to start \(webView.url?.absoluteString ?? "-"): \(error.localizedDescription)")
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        if isMainFrame { navigationActivity = scheduler.now }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow)
            return
        }
        // Hand mailto:, zoommtg:, etc. to the system.
        if !["http", "https", "file", "about", "data", "blob", "javascript"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        // ⌘-click opens the link in a new Tab, as in Safari.
        if navigationAction.navigationType == .linkActivated, navigationAction.modifierFlags.contains(.command) {
            onOpenInNewTab?(url)
            decisionHandler(.cancel)
            return
        }
        // A link or a redirect to a page that only the Host can load.
        if isMainFrame, host != nil, TabURL.nameOnItsMachine(url.absoluteString) != nil {
            load(url)
            decisionHandler(.cancel)
            return
        }
        if isMainFrame { historyLoads.decide(navigationAction.navigationType, byAgent: agentCommands > 0) }
        decisionHandler(.allow)
    }
}

/// Says that a page is on the Host of its Window, and what to do about it.
struct HostNote: Equatable {
    let page: String
    let host: String

    var title: String { "\(page) is on \(host)" }
    static let advice = "This Mac cannot load it. Change the Tab to an address that this Mac can reach."
}

/// The parent of a Tab's page and its docked inspector. WebKit keeps the page
/// above a bottom inspector and keeps the page's top edge where it is. When a
/// Tab host shows it at zero size first, autoresizing loses that edge and the
/// page grows past the top of the parent. So on each resize the page fills the
/// parent again, and WebKit then moves it up above the inspector.
private final class PageView: NSView {
    private let page: NSView

    init(page: NSView) {
        self.page = page
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        page.frame = bounds
    }
}
