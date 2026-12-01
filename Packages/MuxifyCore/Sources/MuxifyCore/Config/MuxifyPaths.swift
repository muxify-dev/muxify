import Foundation

/// Where Muxify keeps its files, by one rule for the app and the command line tool:
/// an XDG variable that is set but empty counts as unset.
public struct MuxifyPaths: Equatable, Sendable {
    /// `$XDG_STATE_HOME/muxify`: the Topic records and the Worktrees Muxify made.
    public let state: URL
    /// MUXIFY_CONFIG when it is set and not empty, so each launch can choose its Config; else the XDG path.
    public let configFile: URL
    /// `HOME`, else the account's home: a process started with its own `HOME`, such as a test's, keeps every per-home
    /// file, the Agents' Transcripts too, in it. `NSHomeDirectory()` alone reads the account on macOS.
    public let home: String

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, home: String? = nil) {
        let home = home ?? environment["HOME"] ?? NSHomeDirectory()
        self.home = home
        func value(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
        state = URL(fileURLWithPath: value("XDG_STATE_HOME") ?? home + "/.local/state", isDirectory: true)
            .appendingPathComponent("muxify", isDirectory: true)
        if let path = value("MUXIFY_CONFIG") {
            configFile = URL(fileURLWithPath: path.hasPrefix("~/") ? home + path.dropFirst() : path)
        } else {
            configFile = URL(fileURLWithPath: (value("XDG_CONFIG_HOME") ?? home + "/.config") + "/muxify/config.yaml")
        }
    }

    /// The state database (`StateDatabase`): one SQLite file that every Muxify process on this machine shares.
    public var stateDatabase: URL { state.appendingPathComponent("muxify.db") }
    /// Where an older Muxify kept every Topic record and the Open Places. Only the import of the state database reads
    /// it, once, and renames it to `topics.json.migrated`.
    public var topicRecords: URL { state.appendingPathComponent("topics.json") }
    /// Where an older Muxify kept Browser History. Only the import of the state database reads it, once, and renames it
    /// to `browser-history.json.migrated`.
    public var browserHistory: URL { state.appendingPathComponent("browser-history.json") }
    /// Every new Worktree goes to `<worktrees>/<sessionPath name>/<slug>`. Settle removes only Worktrees inside it.
    public var worktrees: URL { state.appendingPathComponent("worktrees", isDirectory: true) }
    /// The `SessionPathCache` file of this Mac for `nil`, else of the Remote Environment with this name. The name
    /// is percent-encoded, so that each name gives a file name of its own.
    public func sessionPathCache(remote name: String?) -> URL {
        let file = name.map { "remote-" + ($0.addingPercentEncoding(withAllowedCharacters: Self.fileNameCharacters) ?? "") } ?? "local"
        return state.appendingPathComponent("session-paths", isDirectory: true).appendingPathComponent(file + ".json")
    }

    private static let fileNameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
}
