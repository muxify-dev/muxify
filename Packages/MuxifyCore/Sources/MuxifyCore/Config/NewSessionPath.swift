#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// A folder where a new child folder becomes a SessionPath by the roots' own rules, as discovery's `P` lines give it.
public struct SessionPathParent: Equatable, Sendable {
    public let folder: Folder
    public let rootIndex: Int
    /// What a child's name must match, when the root's last path part is a glob at depth 0, such as `proj-*`.
    public let namePattern: String?

    public init(folder: Folder, rootIndex: Int, namePattern: String?) {
        self.folder = folder
        self.rootIndex = rootIndex
        self.namePattern = namePattern
    }
}

/// Why a new folder cannot be made. The palette shows `message` on a blocked row and the CLI prints it, so no
/// caller words a refusal of its own.
public enum NewFolderRefusal: Error, Equatable, Sendable {
    case empty
    case nested
    case hidden
    case notMatching(String)
    /// The new folder's Session name is the name of another folder's Session.
    case nameTaken(name: String, folder: Folder)
    /// No `sessions.paths` root makes a SessionPath of a new folder in this path's parent.
    case notAParent(String)
    /// A folder or file is there already, and it is not an empty folder.
    case notEmpty(String)

    public var message: String {
        switch self {
        case .empty: "Type a name."
        case .nested: "One folder. Choose a deeper parent."
        case .hidden: "Discovery skips hidden folders."
        case .notMatching(let pattern): "Must match \(pattern)."
        case .nameTaken(let name, let folder): "\(name) is \(folder.path)"
        case .notAParent(let path): "No sessions.paths root makes a Session Path of a new folder in \((path as NSString).deletingLastPathComponent)."
        case .notEmpty(let path): "\(path) exists and is not empty."
        }
    }
}

extension NewFolderRefusal: LocalizedError {
    public var errorDescription: String? { message }
}

/// A new folder inside a `sessions.paths` root. It belongs to discovery, which knows the roots, their depths and
/// `display_depth`, and which already runs on the machine that has the folders.
public enum NewSessionPath {
    public struct Plan: Equatable, Sendable {
        public let folder: Folder
        /// The Session name discovery gives the folder: the root's `display_depth` trailing parts.
        public let name: String
        /// The SessionPath already at `folder`, which the caller uses as it is.
        public let existing: SessionPath?
    }

    /// The checks of the name alone, before a parent is known.
    public static func refusal(name: String) -> NewFolderRefusal? {
        if name.allSatisfy(\.isWhitespace) { return .empty }
        if name.contains("/") { return .nested }
        if name.hasPrefix(".") { return .hidden }
        return nil
    }

    public static func plan(name: String, in parent: SessionPathParent, roots: [SessionPathRoot],
                            sessionPaths: [SessionPath]) -> Result<Plan, NewFolderRefusal> {
        if let refusal = refusal(name: name) { return .failure(refusal) }
        if let pattern = parent.namePattern, fnmatch(pattern, name, 0) != 0 { return .failure(.notMatching(pattern)) }
        let folder = Folder(path: parent.folder.path + "/" + name, real: parent.folder.real + "/" + name)
        // The parents come from the last discovery and the roots from the current Config, which can have fewer roots.
        let displayDepth = roots.indices.contains(parent.rootIndex) ? roots[parent.rootIndex].displayDepth : 1
        let sessionName = (parent.folder.path.split(separator: "/").map(String.init) + [name]).suffix(displayDepth)
            .map(SessionPath.sessionName).joined(separator: "/")
        let existing = sessionPaths.first { $0.folder == folder }
        let others = sessionPaths.filter { $0.folder != folder }
        if let taken = others.flatMap(SessionChoice.choices).first(where: { $0.name == sessionName }) {
            return .failure(.nameTaken(name: sessionName, folder: taken.directory))
        }
        return .success(Plan(folder: folder, name: sessionName, existing: existing))
    }

    /// Makes the folder at `path` on this machine if a root makes a SessionPath of it, then finds the SessionPaths
    /// again, saves them in `cache` and returns the new one. An empty folder that is there already counts as made, so
    /// a second call, or a call that races with the user's own `mkdir`, gives the same answer.
    public static func make(path: String, roots: [SessionPathRoot], aliases: [String: String],
                            cache: SessionPathCache?) throws -> SessionPath {
        let location = Folder.local(path)
        let parentPath = (location.path as NSString).deletingLastPathComponent
        let name = (location.path as NSString).lastPathComponent
        guard let output = SessionPathDiscovery.output(for: roots),
              let parent = SessionPathDiscovery.parents(in: output, roots: roots).first(where: { $0.folder == Folder.local(parentPath) })
        else { throw NewFolderRefusal.notAParent(location.path) }
        let sessionPaths = SessionPathDiscovery.sessionPaths(in: output, roots: roots, aliases: aliases)
        let target = try plan(name: name, in: parent, roots: roots, sessionPaths: sessionPaths).get()
        try createEmptyFolder(at: location.path)
        guard let found = SessionPathDiscovery.output(for: roots) else { throw NewFolderRefusal.notAParent(location.path) }
        cache?.save(found, for: SessionPathDiscovery.arguments(for: roots))
        guard let made = SessionPathDiscovery.sessionPaths(in: found, roots: roots, aliases: aliases).first(where: { $0.folder == target.folder })
        else { throw NewFolderRefusal.notAParent(location.path) }
        return made
    }

    private static func createEmptyFolder(at path: String) throws {
        let fileManager = FileManager.default
        do { return try fileManager.createDirectory(atPath: path, withIntermediateDirectories: false) } catch {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { throw error }
            guard isDirectory.boolValue, (try? fileManager.contentsOfDirectory(atPath: path))?.isEmpty == true else {
                throw NewFolderRefusal.notEmpty(path)
            }
        }
    }
}
