import Foundation

/// What a remembered Worktree's folder holds now.
public enum WorktreeFolder: Hashable, Sendable {
    /// No folder, or an empty one, which git fills.
    case missing
    /// A git checkout of this branch.
    case checkout(branch: String)
    /// Anything else: a checkout with no branch, a folder of other files, a file.
    case other
}

/// Answers what is at a folder, so that Reopen's plan reads no disk itself. The service and the app give it `onDisk`;
/// a test gives it a table.
public struct WorktreeFolders: Sendable {
    private let find: @Sendable (String) -> WorktreeFolder

    public init(_ find: @escaping @Sendable (String) -> WorktreeFolder) { self.find = find }

    public func at(_ path: String) -> WorktreeFolder { find(path) }

    /// No folder anywhere.
    public static let empty = WorktreeFolders { _ in .missing }

    /// The disk. It reads the HEAD file of a checkout and starts no process, so the app may ask it on every redraw.
    public static let onDisk = WorktreeFolders { path in
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: path, isDirectory: &isFolder) else { return .missing }
        guard isFolder.boolValue else { return .other }
        if (try? files.contentsOfDirectory(atPath: path))?.isEmpty == true { return .missing }
        // A linked Worktree's `.git` is a file that names its git folder; a main checkout's is that folder.
        var gitFolder = path + "/.git"
        if let pointer = try? String(contentsOfFile: gitFolder, encoding: .utf8), pointer.hasPrefix("gitdir:") {
            let target = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            gitFolder = target.hasPrefix("/") ? target : path + "/" + target
        }
        let prefix = "ref: refs/heads/"
        guard let head = try? String(contentsOfFile: gitFolder + "/HEAD", encoding: .utf8), head.hasPrefix(prefix) else { return .other }
        return .checkout(branch: String(head.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
