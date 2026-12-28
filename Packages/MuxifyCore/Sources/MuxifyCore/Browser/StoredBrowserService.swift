import Foundation

/// Answers the Browser commands that need no page while no app shows the Window (ADR 0084). It reads and edits the Window's
/// options, so every client gets the change, and the App Window that comes later shows it.
public struct StoredBrowserService {
    private let run: ([String]) throws -> String
    private let paths: MuxifyPaths?

    /// `run` gives tmux one command and returns its answer. `paths` has the Browser History that gives `tabs` the titles
    /// that the Window does not have; nil reads none.
    public init(paths: MuxifyPaths?, run: @escaping ([String]) throws -> String) {
        self.paths = paths
        self.run = run
    }

    /// The app's reply to the same request, or nil for a command that needs a page.
    public func reply(to request: BrowserAgentRequest) throws -> BrowserAgentReply? {
        switch request.command {
        case .tabs: return .tabs(try tabs(of: request.window))
        case .open(let input):
            guard let url = Omnibox.url(for: input)?.absoluteString else { return .failure("'\(input)' is not a URL") }
            return try editing(request) { request.tab == nil ? try open(url, in: $0) : try navigate(request, to: url, in: $0) }
        case .close: return try editing(request) { try close(request, in: $0) }
        case .eval, .screenshot, .snapshot, .click, .fill, .press, .wait: return nil
        }
    }

    /// The Tabs that the app shows for `target`, a Window or a Pane id, when it next reads the Window.
    public func tabs(of target: String) throws -> [BrowserAgentTab] {
        let read = try read(target)
        return read.stored.agentTabs(opening: read.openRequests, history: paths.flatMap(history))
    }

    private func history(_ paths: MuxifyPaths) -> BrowserHistoryStore? {
        let config = Config.load(path: paths.configFile.path, read: { try? String(contentsOfFile: $0, encoding: .utf8) })
        return (try? config.get().browser.history) == true ? BrowserHistoryStore(paths: paths) : nil
    }

    private func editing(_ request: BrowserAgentRequest, _ edit: (WindowID) throws -> BrowserAgentReply) throws -> BrowserAgentReply {
        guard let window = WindowID(rawValue: request.window) else { return .failure(StoredBrowser.noWindow(request.window)) }
        do { return try edit(window) }
        catch let error as TabEditError { return .failure(error.description) }
        catch TopicEditFailure.sourceUnavailable { return .failure(StoredBrowser.noWindow(request.window)) }
    }

    private func open(_ url: String, in window: WindowID) throws -> BrowserAgentReply {
        let asked = WindowTab(id: UUID(), url: url)
        let edited = try WindowTabEditor(run: run).apply([.open([asked], at: nil)], to: window)
        let tabs = edited.windows[window.rawValue] ?? WindowTabs()
        let tab = tabs[edited.opened[asked.id] ?? asked.id] ?? asked
        var view = try read(window.rawValue).stored.view
        view.activeTab = tab.id
        view.layout.show(.browser)
        _ = try run(StoredBrowser.setOptionArgs(view.optionValues(tabs: tabs), windowID: window.rawValue))
        return .opened(BrowserAgentTab(id: tab.id, url: tab.url, title: tab.title, active: true))
    }

    private func navigate(_ request: BrowserAgentRequest, to url: String, in window: WindowID) throws -> BrowserAgentReply {
        guard let id = request.tab else { return .failure(noTab(request)) }
        let edited = try WindowTabEditor(run: run).apply([.navigate(id, url: url, title: "")], to: window)
        guard let tab = edited.windows[request.window]?[id] else { return .failure(noTab(request)) }
        let active = try read(request.window).stored.view.activeTab == id
        return .opened(BrowserAgentTab(id: id, url: tab.url, title: tab.title, active: active))
    }

    private func close(_ request: BrowserAgentRequest, in window: WindowID) throws -> BrowserAgentReply {
        let stored = try read(request.window).stored
        guard let id = request.tab ?? stored.view.activeTab, stored.tabs[id] != nil else { return .failure(noTab(request)) }
        _ = try WindowTabEditor(run: run).apply([.close([id], entry: UUID())], to: window)
        return .done
    }

    private func noTab(_ request: BrowserAgentRequest) -> String {
        request.tab.map { StoredBrowser.noTab($0, window: request.window) } ?? StoredBrowser.noTabs(window: request.window)
    }

    /// Window options, read through one of the Window's Panes, because `list-panes` refuses a target that is not there.
    private func read(_ target: String) throws -> (stored: StoredBrowser, openRequests: [String]) {
        let viewOptions = [Tmux.activeTabOption, Tmux.activeTabIDOption, Tmux.shownOption, Tmux.maximizeOption, Tmux.openOption]
        let format = (["window_id"] + WindowTabs.Options.names + viewOptions).map { "#{\($0)}" }.joined(separator: Tmux.separator) + Tmux.lineEnd
        for _ in 0..<3 {
            let line = try run(["list-panes", "-t", target, "-F", format]).split(separator: "\n").first ?? ""
            guard line.hasSuffix(Tmux.lineEnd) else { continue }
            let values = line.dropLast(Tmux.lineEnd.count).components(separatedBy: Tmux.separator)
            let view = Array(values.suffix(viewOptions.count))
            guard let options = WindowTabs.Options(Array(values.dropFirst().dropLast(viewOptions.count))) else { continue }
            let tabs = WindowTabs(window: values[0], options: options)
            return (StoredBrowser(tabs: tabs, view: BrowserView(tabs: tabs, activeTabOption: view[0], activeTabIDOption: view[1],
                                                                shownOption: view[2], maximizeOption: view[3])),
                    view[4].split(separator: " ").map(String.init))
        }
        throw TmuxError.cutShort
    }
}

extension StoredBrowser {
    /// What a read of a target that names no Window or Pane says.
    public static func noWindow(_ target: String) -> String { "no tmux Window or Pane '\(target)'" }

    public static func noTab(_ id: UUID, window: String) -> String {
        "tmux Window \(window) has no Tab \(id). muxify browser tabs lists them."
    }

    public static func noTabs(window: String) -> String {
        "the Browser of tmux Window \(window) has no Tab. Run muxify browser open --json <url>."
    }
}
