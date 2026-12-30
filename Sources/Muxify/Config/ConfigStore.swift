import AppKit
import Observation
import UniformTypeIdentifiers
import MuxifyCore

/// The live Config. It loads the Ghostty config the Config names into
/// libghostty, applies the Browser section to every Tab and to Browser History, turns Diagnostics on or off, applies
/// the `update` section to the updater, and when the Config, a
/// Config Override it names or any Ghostty config file changes it reads the Config again and reloads the Ghostty config.
@Observable
final class ConfigStore {
    let path: String
    private var loaded = LoadedConfig()
    /// The last Config that read without a syntax error.
    var config: Config { loaded.config }
    /// What the banner lists: the skipped values or the syntax error.
    var problems: [ConfigProblem] { loaded.problems }
    /// The user closed the problems banner. The next reload shows it again.
    var problemsDismissed = false

    @ObservationIgnored private var filesStamp = ""
    /// Counts the reloads, so that a look can tell that one overtook it.
    @ObservationIgnored private var reloads = 0
    @ObservationIgnored private var isLooking = false
    @ObservationIgnored private var watcher: Scheduled?
    @ObservationIgnored private let scheduler: any Scheduler
    /// Only the app's own store turns Diagnostics on or off and applies `update`, so a store in a test never starts
    /// either.
    private let appliesAppSettings: Bool
    /// Reads a Config file or a Ghostty config file. A look calls it off the main thread.
    private let read: @Sendable (String) -> String?

    init(path: String = MuxifyPaths().configFile.path, appliesAppSettings: Bool = false,
         scheduler: any Scheduler = SystemScheduler.shared,
         read: @escaping @Sendable (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }) {
        self.path = path
        self.appliesAppSettings = appliesAppSettings
        self.scheduler = scheduler
        self.read = read
        load()
        filesStamp = watched.stamp()
    }

    /// Shows a file in this Mac's editor. A test replaces it, so that no editor opens on the user's screen.
    @ObservationIgnored var showInEditor: (URL) -> Void = { url in
        let workspace = NSWorkspace.shared
        guard let editor = workspace.urlForApplication(toOpen: url) ?? workspace.urlForApplication(toOpen: .plainText) else { return }
        workspace.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Must run before any terminal is created.
    @MainActor func start() {
        GhosttyRuntime.shared.start(ghosttyConfigFile: config.ghosttyConfigFile, theme: config.ghosttyTheme,
                                    searchColors: config.findColors.ghosttySettings)
        watchFiles()
    }

    /// Starts the watcher, which looks every 2 seconds.
    @MainActor func watchFiles() {
        watcher = scheduler.every(.seconds(2)) { [weak self] in
            Task { await self?.reloadIfFilesChanged() }
        }
    }

    /// One look of the watcher: reloads when a watched file changed since the last read. Returns whether it reloaded.
    /// It reads the files off the main thread, so slow file access does not freeze the app. Only one look runs at a
    /// time, and a look that a reload overtakes is thrown away: its files may be those of the Config before.
    @MainActor @discardableResult
    func reloadIfFilesChanged() async -> Bool {
        guard !isLooking else { return false }
        isLooking = true
        defer { isLooking = false }
        let watched = watched, reloadsBefore = reloads
        let stamp = await Task.detached(priority: .utility) { watched.stamp() }.value
        guard reloads == reloadsBefore, stamp != filesStamp else { return false }
        reload()
        return true
    }

    func reload() {
        // Stamped before the files are read, so a save while they are read is a change at the next look.
        let stamp = watched.stamp()
        reloads += 1
        load()
        problemsDismissed = false
        GhosttyRuntime.shared.reloadConfig(ghosttyConfigFile: config.ghosttyConfigFile, theme: config.ghosttyTheme,
                                           searchColors: config.findColors.ghosttySettings)
        filesStamp = stamp
    }

    /// Takes the SessionPaths found for `source`'s `sessions`, unless that section changed while they were found.
    func updateSessionPaths(_ sessionPaths: [SessionPath], foundFor source: Config) {
        guard config.sessionRoots == source.sessionRoots, config.sessionAliases == source.sessionAliases,
              config.sessionPaths != sessionPaths else { return }
        loaded.update(sessionPaths: sessionPaths)
    }

    /// Opens the Config in the app registered for YAML, or the plain-text
    /// editor, first writing a commented template when there is no Config yet.
    func openInEditor() {
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Config.template.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                Diagnostics.report("cannot create the Config at \(path): \(error)")
                return
            }
        }
        showInEditor(url)
    }

    private func load() {
        loaded.update(with: Config.load(path: path, read: read))
        // Before the problems, so they reach the diagnostics log too.
        if appliesAppSettings {
            Diagnostics.setEnabled(config.diagnostics.enabled, displayLinks: config.diagnostics.displayLinks)
        }
        for problem in loaded.problems { Diagnostics.report("config: \(problem)") }
        if appliesAppSettings {
            // Nil at launch, before the updater starts with this Config (SparkleUpdater.startIfConfigured).
            let update = config.update
            MainActor.assumeIsolated { UpdateModel.shared?.apply(update) }
        }
        BrowserPageScripts.setVimKeys(config.browser.vimKeys)
        BrowserHistory.shared.setEnabled(config.browser.history)
    }

    /// The files a look watches, by the current Config. A change to the `override` list is a change to the Config, and
    /// the look after that reload watches the new list.
    var watched: WatchedConfigFiles {
        WatchedConfigFiles(path: path, overrides: config.overrides, ghosttyConfigFile: config.ghosttyConfigFile, read: read)
    }
}

/// What a look for changed files needs from the Config, as a value, so that the look can run off the main thread.
struct WatchedConfigFiles: Sendable {
    let path: String
    let overrides: [String]
    let ghosttyConfigFile: String?
    let read: @Sendable (String) -> String?

    /// Every file the Config or the Ghostty config can come from: the Config, the Config Overrides it names and the
    /// Ghostty config files, including missing ones. It reads the Ghostty config files to find those they include.
    var files: [String] {
        Set([path] + overrides + ghosttyFiles).sorted()
    }

    /// Modification times of every watched file, including missing ones, so creating a file is a change too.
    func stamp() -> String {
        let fm = FileManager.default
        return files.map { path in
            let date = (try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date
            return "\(path)@\(date?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|")
    }

    /// The files libghostty reads: Ghostty's default files, the file the
    /// Config names, the files those include, and custom themes.
    private var ghosttyFiles: [String] {
        let home = NSHomeDirectory()
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? "\(home)/.config"
        let directories = ["\(xdg)/ghostty", "\(home)/Library/Application Support/com.mitchellh.ghostty"]
        let roots = directories.flatMap { ["\($0)/config", "\($0)/config.ghostty"] } + (ghosttyConfigFile.map { [$0] } ?? [])
        var files = roots.flatMap { ConfigFileSet(root: $0, read: read).files }
        for directory in directories {
            let themes = "\(directory)/themes"
            files += [themes] + ((try? FileManager.default.contentsOfDirectory(atPath: themes)) ?? []).map { "\(themes)/\($0)" }
        }
        return files
    }
}
