import Foundation

/// The git that Muxify's own git commands run on this machine.
///
/// On a Mac with only the Command Line Tools or Xcode, `git` on PATH is `/usr/bin/git`: Apple's `xcrun` shim, which
/// finds the real binary again on every call. That is about 11 ms a call against about 4 ms for the real binary
/// (`git rev-parse HEAD`), and a Git View read runs about 27 git commands, so the shim alone adds about 0.25 s to each
/// read. So when `git` on PATH is the shim, Muxify asks `xcrun --find git` for the real binary once per launch, in the
/// background on its first git command, and runs that binary from then on.
///
/// Scripts reach it through a folder that holds only a `git` link to it, put first on their PATH: everything else
/// they run resolves as before, and the PATH of the Terminal, the Panes and the programs Muxify starts for the user is
/// unchanged. Until the lookup ends, when it fails and once the binary is gone, Muxify runs the `git` it ran before.
public final class GitBinary: @unchecked Sendable {
    public static let shared = GitBinary()

    /// Apple's shim on a Mac, and what the Topics' direct git calls ran before the lookup.
    public static let shim = "/usr/bin/git"

    private let path: @Sendable () -> String?
    private let find: @Sendable () throws -> String
    private let folder: URL
    private let lock = NSLock()
    private var started = false
    private var found: String?

    /// `path` is the PATH that names the `git` Muxify would run, `find` runs `xcrun --find git`, and `folder` gets the
    /// `git` link.
    init(path: @escaping @Sendable () -> String? = { ProcessInfo.processInfo.environment["PATH"] },
         find: @escaping @Sendable () throws -> String = {
             try CommandRunner().run(CommandInvocation(executable: "/usr/bin/xcrun", arguments: ["--find", "git"]))
         },
         folder: URL = FileManager.default.temporaryDirectory
             .appendingPathComponent("muxify-\(ProcessInfo.processInfo.processIdentifier)-git")) {
        self.path = path
        self.find = find
        self.folder = folder
    }

    /// The real binary while it is there. Nil while Muxify runs the `git` it ran before.
    public var binary: String? {
        start()
        lock.lock()
        defer { lock.unlock() }
        guard let found, FileManager.default.isExecutableFile(atPath: found) else { return nil }
        // macOS can clear old items from the temporary folder while Muxify runs.
        guard FileManager.default.isExecutableFile(atPath: link) || (try? makeLink(to: found)) != nil else { return nil }
        return found
    }

    /// The program a direct git call runs: the real binary, or `/usr/bin/git` as before.
    public var executable: String { binary ?? Self.shim }

    /// `environment` with the folder of the `git` link first on its PATH. Nil while Muxify runs the `git` it ran
    /// before, so a script keeps the app's own environment.
    public func environment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String]? {
        guard binary != nil else { return nil }
        var environment = environment
        environment["PATH"] = [folder.path, environment["PATH"]].compactMap { $0 }.joined(separator: ":")
        return environment
    }

    /// Starts the lookup in the background, once.
    public func start() {
        guard begin() else { return }
        DispatchQueue.global(qos: .utility).async { self.finish() }
    }

    /// Looks up now, once. `make bench-git` waits for it, so it times the binary the app runs.
    public func lookUp() {
        guard begin() else { return }
        finish()
    }

    private var link: String { folder.appendingPathComponent("git").path }

    private func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if started { return false }
        started = true
        return true
    }

    private func finish() {
        let real = realBinary()
        lock.lock()
        found = real
        lock.unlock()
    }

    /// The binary `xcrun --find git` names, linked from `folder`, when the first `git` on PATH is Apple's shim.
    private func realBinary() -> String? {
        #if os(macOS)
        let fm = FileManager.default
        let git = (path() ?? "").split(separator: ":").lazy.map { $0 + "/git" }.first { fm.isExecutableFile(atPath: $0) }
        guard git == Self.shim, let real = try? find().trimmingCharacters(in: .whitespacesAndNewlines),
              fm.isExecutableFile(atPath: real), (try? makeLink(to: real)) != nil else { return nil }
        return real
        #else
        return nil
        #endif
    }

    /// `folder` with only a `git` link to `real`. A folder left by an earlier process with this one's id goes first.
    private func makeLink(to real: String) throws {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    }
}
