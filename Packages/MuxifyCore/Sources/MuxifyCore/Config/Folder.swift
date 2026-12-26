import Foundation

/// A folder on one machine. `path` is the spelling Muxify shows, writes to Topic records and gives to tmux, such as
/// the Config's `~/Dev/app` through a symlinked `~/Dev`. `real` is where it leads with symlinks resolved, as git,
/// `pwd -P` and tmux's `pane_current_path` give it. Two Folders are the same folder when their real paths are equal,
/// so no spelling of a path decides a match.
public struct Folder: Hashable, Sendable, CustomStringConvertible {
    public let path: String
    public let real: String

    /// A folder whose real path the machine that owns it gave, such as the discovery script's `pwd -P`.
    public init(path: String, real: String) {
        self.path = Self.lexical(path)
        self.real = Self.lexical(real)
    }

    /// A folder on this Mac, resolved with `realpath`. A folder that is gone resolves its nearest parent that is
    /// not, so a removed Worktree still compares with the folder it was in.
    public static func local(_ path: String) -> Folder {
        let shown = lexical(path)
        var existing = shown
        var missing: [String] = []
        while !existing.isEmpty, existing != "/" {
            if let resolved = realpath(existing, nil) {
                defer { free(resolved) }
                return Folder(path: shown, real: ([String(cString: resolved)] + missing.reversed()).joined(separator: "/"))
            }
            missing.append((existing as NSString).lastPathComponent)
            existing = (existing as NSString).deletingLastPathComponent
        }
        return Folder(path: shown, real: shown)
    }

    /// The folder on this machine at `path`; nil when no directory is there.
    public static func existingDirectory(_ path: String) -> Folder? {
        var isDirectory: ObjCBool = false
        let folder = local(path)
        guard FileManager.default.fileExists(atPath: folder.real, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return folder
    }

    public static func == (lhs: Folder, rhs: Folder) -> Bool { lhs.real == rhs.real }
    public func hash(into hasher: inout Hasher) { hasher.combine(real) }

    /// True for this folder and every folder below it.
    public func contains(_ other: Folder) -> Bool { relative(other.real, to: real) != nil }

    public var description: String { path }

    /// `.` and `..` and repeated `/` removed, by the text alone. Foundation's `standardizingPath` also drops
    /// `/private` from `/private/tmp`, which `realpath` and git keep, so it is not used for real paths.
    static func lexical(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

/// The part of `path` below `folder`, empty for `folder` itself, or nil when `path` is not inside it. An empty path,
/// such as a record's missing `repository_path`, names no folder, so it holds nothing.
private func relative(_ path: String, to folder: String) -> String? {
    guard !folder.isEmpty else { return nil }
    if path == folder { return "" }
    let prefix = folder == "/" ? "/" : folder + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
}

/// Turns a path that one machine gave into a Folder. This Mac resolves with `realpath`. A Remote Environment cannot,
/// so it maps the path through the folders that discovery found there, whose real paths that machine gave.
public enum FolderResolver: Sendable {
    case local
    case indexed(KnownFolders)

    public static func known(_ folders: [Folder]) -> FolderResolver { .indexed(KnownFolders(folders)) }

    /// A Remote Environment's resolver: its SessionPaths' folders and their Worktrees' folders, as discovery found them.
    public static func remote(_ sessionPaths: [SessionPath]) -> FolderResolver {
        .known(sessionPaths.flatMap { [$0.folder] + $0.layout.worktrees.map(\.folder) })
    }

    /// `path` in either spelling: the nearest known folder that holds it, by its shown path or by its real path,
    /// gives the other one, so a known `/` does not hide a nearer folder. A path in no known folder is taken as real.
    public func folder(_ path: String) -> Folder {
        switch self {
        case .local: return .local(path)
        case .indexed(let known): return known.folder(path)
        }
    }
}

/// Folders of one machine by both of their spellings, so that a look for the one that holds a path takes one step for
/// each part of the path, not one for each folder. A Config can find thousands of folders, and discovery looks up each
/// Worktree among all of them.
public struct KnownFolders: Sendable {
    /// Each spelling, with its folder and whether it is the shown one. The first folder with a spelling keeps it.
    private var spellings: [String: (folder: Folder, isShown: Bool)] = [:]

    init(_ folders: [Folder]) {
        spellings.reserveCapacity(folders.count * 2)
        for folder in folders {
            for (spelling, isShown) in [(folder.path, true), (folder.real, false)] where !spelling.isEmpty && spellings[spelling] == nil {
                spellings[spelling] = (folder, isShown)
            }
        }
    }

    fileprivate func folder(_ path: String) -> Folder {
        let path = Folder.lexical(path)
        for holder in ancestors(of: path) {
            guard let known = spellings[holder], let rest = relative(path, to: holder) else { continue }
            return known.isShown ? Folder(path: path, real: joined(known.folder.real, rest)) : Folder(path: joined(known.folder.path, rest), real: path)
        }
        return Folder(path: path, real: path)
    }

    private func joined(_ folder: String, _ rest: String) -> String { rest.isEmpty || folder == "/" ? folder + rest : folder + "/" + rest }
}

/// A set of folders that tells whether one of them holds a folder, in one step for each part of its path.
struct FolderSet {
    private var reals: Set<String> = []

    init(_ folders: [Folder] = []) { folders.forEach { insert($0) } }

    /// Whether the folder was not in the set yet.
    @discardableResult
    mutating func insert(_ folder: Folder) -> Bool { reals.insert(folder.real).inserted }

    /// True when a folder of the set is `folder` or a folder above it, as `Folder.contains` says.
    func holds(_ folder: Folder) -> Bool { !folder.real.isEmpty && ancestors(of: folder.real).contains(where: reals.contains) }
}

/// `path` and each folder above it, nearest first: `/a/b`, `/a`, `/`.
private func ancestors(of path: String) -> UnfoldFirstSequence<String> {
    sequence(first: path) { below in
        guard below != "/", let slash = below.lastIndex(of: "/") else { return nil }
        return slash == below.startIndex ? "/" : String(below[..<slash])
    }
}
