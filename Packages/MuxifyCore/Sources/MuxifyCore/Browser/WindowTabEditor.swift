import Foundation

/// What the edits left: the Tabs of each Window that they named, with the new revision.
public struct EditedTabs: Hashable, Sendable {
    /// By Window id. Two Windows after a `move`.
    public var windows: [String: WindowTabs]
    /// For each Tab that an `open` did not open because the Window shows its page already: the id asked for, and the id of
    /// the Tab that is there.
    public var opened: [UUID: UUID]

    public init(windows: [String: WindowTabs], opened: [UUID: UUID] = [:]) {
        self.windows = windows
        self.opened = opened
    }
}

extension EditedTabs: Codable {
    private enum CodingKeys: String, CodingKey { case windows, opened }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let opened = try values.decodeIfPresent([String: UUID].self, forKey: .opened) ?? [:]
        self.init(windows: try values.decode([String: WindowTabs].self, forKey: .windows),
                  opened: Dictionary(opened.compactMap { key, id in UUID(uuidString: key).map { ($0, id) } }, uniquingKeysWith: { first, _ in first }))
    }

    // Swift writes a Dictionary with UUID keys as an array.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(windows, forKey: .windows)
        if !opened.isEmpty {
            try values.encode(Dictionary(uniqueKeysWithValues: opened.map { ($0.key.uuidString, $0.value) }), forKey: .opened)
        }
    }
}

public enum TabEditError: Error, Equatable, CustomStringConvertible {
    case unsharedURL(String)
    case tooLarge
    case busy

    public var description: String {
        switch self {
        case .unsharedURL(let url):
            url.utf8.count > WindowTab.urlLimit
                ? "This address has \(url.utf8.count) bytes. A Window's Tabs take an address of at most \(WindowTab.urlLimit) bytes."
                : "A Window's Tabs cannot hold the address '\(url)'."
        case .tooLarge: "The Window has too many Tabs: tmux cannot take their addresses and titles in one command. Close some Tabs first."
        case .busy: "Other programs changed the Window's Tabs at the same time. Try again."
        }
    }
}

/// Puts edits on the Windows of a tmux server. It reads the Tabs and their revision, applies the edits, and gives tmux one
/// command that writes the result only while the revision is still that one; else it reads again. tmux runs the check and
/// the writes with no other client's command between them, so no edit is lost, whoever else writes.
public struct WindowTabEditor {
    private let run: ([String]) throws -> String

    public init(server: any TmuxRunning) { run = { try server.run($0) } }

    /// `run` gives tmux one command and returns its answer.
    public init(run: @escaping ([String]) throws -> String) { self.run = run }

    /// tmux refuses a longer command from its client: its message holds 16 KB with a header.
    static let commandLimit = 16_000
    /// Each lost turn is another writer's write, so this many in a row means that a check never passes.
    private static let turns = 200

    /// Puts all of `edits` on `window` in one write.
    public func apply(_ edits: [TabEdit], to window: WindowID) throws -> EditedTabs {
        if let url = edits.lazy.compactMap(\.unsharedURL).first { throw TabEditError.unsharedURL(url) }
        let names = Self.windows(of: edits, on: window)
        for _ in 0..<Self.turns {
            guard let options = try read(names) else { continue }
            let old = Dictionary(uniqueKeysWithValues: options.map { ($0.key, WindowTabs(window: $0.key, options: $0.value)) })
            var edited = Self.edited(old, by: edits, in: window.rawValue)
            let changed = names.filter { edited.windows[$0] != old[$0] }
            if changed.isEmpty { return edited }
            if let bare = changed.first(where: { options[$0]?.hasIDs == false }), let bareOptions = options[bare], let tabs = old[bare] {
                try storeIDs(tabs, of: bare, options: bareOptions)
                continue
            }
            for name in changed { edited.windows[name]?.revision += 1 }
            if try write(edited.windows.filter { changed.contains($0.key) }, checking: options) { return edited }
        }
        throw TabEditError.busy
    }

    /// The Windows that `edits` on `window` can change.
    static func windows(of edits: [TabEdit], on window: WindowID) -> [String] {
        edits.reduce(into: [window.rawValue]) { names, edit in
            if case .move(_, let target) = edit, !names.contains(target.rawValue) { names.append(target.rawValue) }
        }
    }

    static func edited(_ windows: [String: WindowTabs], by edits: [TabEdit], in window: String) -> EditedTabs {
        var edited = EditedTabs(windows: windows)
        guard var tabs = windows[window] else { return edited }
        for asked in edits {
            let edit = asked.using(edited.opened)
            if case .move(let ids, let target) = edit {
                guard target.rawValue != window else { continue }
                edited.windows[target.rawValue]?.receive(tabs.tabs.filter { ids.contains($0.id) })
            }
            tabs.apply(edit)
            edited.opened.merge(tabs.tabsInstead(of: edit)) { _, new in new }
        }
        edited.windows[window] = tabs
        return edited
    }

    // MARK: tmux

    /// Each Window's options, or nil when tmux cut its answer short (`Tmux.isWhole`).
    private func read(_ windows: [String]) throws -> [String: WindowTabs.Options]? {
        let fields = (["window_id"] + WindowTabs.Options.names).map { "#{\($0)}" }.joined(separator: Tmux.separator) + Tmux.lineEnd
        let format = windows.map { "#{?#{==:#{window_id},\($0)},\(fields),}" }.joined()
        let output = try run(["list-windows", "-a", "-F", format])
        var options: [String: WindowTabs.Options] = [:]
        for line in output.split(separator: "\n") {
            guard line.hasSuffix(Tmux.lineEnd) else { return nil }
            let values = line.dropLast(Tmux.lineEnd.count).components(separatedBy: Tmux.separator)
            options[values[0]] = WindowTabs.Options(Array(values.dropFirst()))
        }
        guard windows.allSatisfy({ options[$0] != nil }) else { throw TopicEditFailure.sourceUnavailable }
        return options
    }

    /// Writes the ids that every client gives to Tabs with no ids, or to Tabs that an older Muxify wrote. The options hold
    /// no sign of a later write of an older Muxify, so tmux compares the addresses themselves, through an option, because a
    /// format cannot hold every address.
    private func storeIDs(_ tabs: WindowTabs, of window: String, options: WindowTabs.Options) throws {
        let check = "#{&&:\(Self.revisionIs(options.revision)),#{==:#{\(Tmux.tabsOption)},#{\(Tmux.tabsSeenOption)}}}"
        let writes = Self.idWrites(tabs, of: window, revision: tabs.revision + 1)
        _ = try runChecked(["set-option", "-w", "-t", window, Tmux.tabsSeenOption, Tmux.argument(options.urls), ";",
                            "if-shell", "-F", "-t", window, check, Self.commands(writes), Self.refused, ";",
                            "set-option", "-wqu", "-t", window, Tmux.tabsSeenOption])
    }

    private func write(_ windows: [String: WindowTabs], checking options: [String: WindowTabs.Options]) throws -> Bool {
        var command = Self.commands(windows.sorted { $0.key < $1.key }.flatMap { window, tabs in
            Self.sets(tabs.sharedOptionValues, of: window) + Self.idWrites(tabs, of: window, revision: tabs.revision)
        })
        var arguments: [String] = []
        for window in windows.keys.sorted() {
            let check = "#{&&:\(Self.revisionIs(options[window]?.revision ?? "")),#{==:#{\(Tmux.tabsOption)},#{\(Tmux.tabsCopyOption)}}}"
            arguments = ["if-shell", "-F", "-t", window, check, command, Self.refused]
            command = Self.command(arguments)
        }
        return try runChecked(arguments)
    }

    private func runChecked(_ arguments: [String]) throws -> Bool {
        guard arguments.reduce(0, { $0 + $1.utf8.count + 1 }) <= Self.commandLimit else { throw TabEditError.tooLarge }
        return try run(arguments).contains(Self.done)
    }

    private static let done = "written"
    private static let refused = "display-message -p refused"

    /// tmux takes a number for the text of a revision; any other text matches no revision.
    private static func revisionIs(_ revision: String) -> String { "#{==:#{\(Tmux.tabsRevisionOption)},\(revision.filter(\.isNumber))}" }

    /// The copy comes from tmux, so the addresses go in the command one time.
    private static func idWrites(_ tabs: WindowTabs, of window: String, revision: Int) -> [[String]] {
        [["set-option", "-wF", "-t", window, Tmux.tabsCopyOption, "#{\(Tmux.tabsOption)}"]]
            + sets([(Tmux.tabIDsOption, tabs.idsOptionValue), (Tmux.tabsRevisionOption, String(revision))], of: window)
    }

    private static func sets(_ values: [(option: String, value: String?)], of window: String) -> [[String]] {
        values.map { option, value in
            value.map { ["set-option", "-w", "-t", window, option, $0] } ?? ["set-option", "-wqu", "-t", window, option]
        }
    }

    private static func commands(_ writes: [[String]]) -> String {
        (writes + [["display-message", "-p", done]]).map(command).joined(separator: " ; ")
    }

    /// The words as text that tmux parses back into the same words.
    private static func command(_ words: [String]) -> String {
        words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}
