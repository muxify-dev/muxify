import Foundation

enum TopicWorktrees {
    /// Missing provenance is never permission to remove a Worktree.
    public static let createdKey = "worktree_created"

    /// The remembered-Session field that names the Muxify Worktree's record (ADR 0062).
    public static let idKey = "worktree_id"

    /// The remembered-Session field that holds the full id of the commit a created Worktree started at.
    public static let baseKey = "base"

    public static func isCreated(_ session: JSONValue) -> Bool { session[createdKey] == .bool(true) }

    /// Whether Muxify made `worktree`: it sits inside Muxify's worktrees folder in the state folder of `paths`, or a
    /// Muxify Worktree record in its state database names it (ADR 0062), wherever `worktrees.root_path` put it. Settle
    /// never removes another Worktree, so the user's own Worktrees, and those Muxify made before the folder existed, stay
    /// wherever they are.
    public static func isInside(_ worktree: Folder, paths: MuxifyPaths) -> Bool {
        let root = Folder.local(paths.worktrees.path)
        if worktree != root && root.contains(worktree) { return true }
        let records = (try? MuxifyWorktreeStore(paths: paths).all()) ?? []
        return records.contains { Folder.local($0.path) == worktree }
    }

    /// The Worktrees Settle may remove: those Muxify made (`isInside`) that the Topic created, with their branch merged.
    public static func merged(in topic: TopicRecord, paths: MuxifyPaths) -> Set<Folder> {
        return Set(topic.sessions.compactMap { session in
            guard isCreated(session), let sessionPath = session["repository_path"]?.string, let path = session["worktree_path"]?.string,
                  let branch = session["branch"]?.string else { return nil }
            let worktree = Folder.local(path)
            guard isInside(worktree, paths: paths), isMerged(.init(repositoryPath: sessionPath, path: path, branch: branch)) else { return nil }
            return worktree
        })
    }

    /// The full id of the commit that `ref` names in the Worktree `base`; with no ref, its HEAD, local unpushed
    /// commits included. The plan records this id, so a branch that moves later does not change where the
    /// Worktree started.
    public static func commit(_ ref: String?, in base: Worktree) throws -> String {
        do {
            return try Shell.run(GitBinary.shared.executable, ["rev-parse", "--verify", "--quiet", "--end-of-options", (ref ?? "HEAD") + "^{commit}"],
                                 directory: base.folder.path).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is ShellError {
            throw TopicRequestError.baseUnavailable(ref: ref ?? "HEAD", worktree: base.folder.path)
        }
    }

    /// Creates the Worktree: on a new branch at its commit, or on the branch that exists.
    public static func add(_ new: TopicPlan.NewWorktree) throws {
        let worktree = new.worktree
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: worktree.path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let arguments = switch new.checkout {
        case .newBranch: worktree.arguments + [new.commit]
        case .existingBranch: ["worktree", "add", worktree.path, worktree.branch]
        }
        _ = try Shell.run(GitBinary.shared.executable, arguments, directory: worktree.repositoryPath)
    }

    /// The commit of the local branch `branch`, which a new Worktree can check out. The service asks before it
    /// changes anything, so git does not refuse halfway through a run.
    public static func branchStart(_ branch: String, in base: Worktree) throws -> String {
        guard let commit = try? Shell.run(GitBinary.shared.executable, ["rev-parse", "--verify", "--quiet", "refs/heads/" + branch + "^{commit}"],
                                          directory: base.folder.path).trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw TopicRequestError.branchUnavailable(branch: branch, worktree: base.folder.path)
        }
        if let path = try checkouts(in: base)[branch] { throw TopicRequestError.branchCheckedOut(branch: branch, worktree: path) }
        return commit
    }

    /// The local branches of the repository of `base`, each with the Worktree that has it checked out.
    public static func branches(in base: Worktree) throws -> [WorktreeStartChoice] {
        let checkouts = try checkouts(in: base)
        return try Shell.run(GitBinary.shared.executable, ["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads"],
                             directory: base.folder.path)
            .split(separator: "\n").map { WorktreeStartChoice(branch: String($0), checkedOutAt: checkouts[String($0)]) }
    }

    /// Each checked-out branch and its Worktree, as `git worktree list --porcelain` gives them.
    private static func checkouts(in base: Worktree) throws -> [String: String] {
        var checkouts: [String: String] = [:]
        var path: String?
        for line in try Shell.run(GitBinary.shared.executable, ["worktree", "list", "--porcelain"], directory: base.folder.path).split(separator: "\n") {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
            if line.hasPrefix("branch refs/heads/"), let path { checkouts[String(line.dropFirst("branch refs/heads/".count))] = path }
        }
        return checkouts
    }

    public static func isMerged(_ worktree: TopicPlan.WorktreeSpec) -> Bool {
        guard let branch = try? Shell.run(GitBinary.shared.executable, ["symbolic-ref", "--short", "HEAD"], directory: worktree.path),
              branch.trimmingCharacters(in: .whitespacesAndNewlines) == worktree.branch else { return false }
        return (try? Shell.run(GitBinary.shared.executable, ["merge-base", "--is-ancestor", "refs/heads/" + worktree.branch, "HEAD"],
                               directory: worktree.repositoryPath)) != nil
    }

    /// Makes the Worktree again in a folder that is gone or empty. A branch that still exists is checked out as it is. A
    /// branch that is gone starts again at `base`, so the recorded `base` stays true; with no `base`, at the HEAD
    /// of the repository folder.
    public static func restore(_ worktree: TopicPlan.WorktreeSpec, base: String?) throws {
        let listed = try Shell.run(GitBinary.shared.executable, ["worktree", "list", "--porcelain"], directory: worktree.repositoryPath)
        let folder = Folder.local(worktree.path)
        // git lists real paths, and a stale entry is removed by the path that git knows it by.
        if let stale = listed.components(separatedBy: "\n").filter({ $0.hasPrefix("worktree ") }).map({ String($0.dropFirst(9)) })
            .first(where: { Folder(path: $0, real: $0) == folder }) {
            _ = try Shell.run(GitBinary.shared.executable, ["worktree", "remove", stale], directory: worktree.repositoryPath)
        }
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: worktree.path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let arguments = branchExists(worktree) ? ["worktree", "add", worktree.path, worktree.branch]
                                               : worktree.arguments + (base.map { [$0] } ?? [])
        _ = try Shell.run(GitBinary.shared.executable, arguments, directory: worktree.repositoryPath)
    }

    /// The folder where git has `worktree`'s branch checked out, other than the Worktree's own folder, which Reopen
    /// makes again.
    private static func checkedOutElsewhere(_ worktree: TopicPlan.WorktreeSpec) throws -> String? {
        let own = Folder.local(worktree.path)
        let listed = try Shell.run(GitBinary.shared.executable, ["worktree", "list", "--porcelain"], directory: worktree.repositoryPath)
        var path: String?
        for line in listed.split(separator: "\n") {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
            if line == "branch refs/heads/" + worktree.branch, let path, Folder(path: path, real: path) != own { return path }
        }
        return nil
    }

    private static func branchExists(_ worktree: TopicPlan.WorktreeSpec) -> Bool {
        (try? Shell.run(GitBinary.shared.executable, ["show-ref", "--verify", "--quiet", "refs/heads/" + worktree.branch],
                        directory: worktree.repositoryPath)) != nil
    }

    /// Refuses the Worktree commands that git would refuse halfway through a run. The service calls this before it
    /// writes the record or runs tmux, so a refusal changes nothing.
    static func check(_ commands: [TopicPlan.Command]) throws {
        for command in commands {
            switch command {
            case .restoreWorktree(let remade):
                let worktree = remade.spec
                guard branchExists(worktree) else {
                    guard let base = remade.base else { continue }
                    guard (try? Shell.run(GitBinary.shared.executable, ["rev-parse", "--verify", "--quiet", "--end-of-options", base + "^{commit}"],
                                          directory: worktree.repositoryPath)) != nil else {
                        throw TopicRequestError.worktreeBaseMissing(base: base, worktree: worktree.path)
                    }
                    continue
                }
                if let path = try checkedOutElsewhere(worktree) { throw TopicRequestError.branchCheckedOut(branch: worktree.branch, worktree: path) }
            case .removeMergedWorktree(let worktree), .removeCleanWorktree(let worktree):
                // An explicit mode, so that a status.showUntrackedFiles=no setting does not hide the untracked files
                // that make git worktree remove refuse.
                let status = try Shell.run(GitBinary.shared.executable, ["status", "--porcelain", "--untracked-files=normal"], directory: worktree.path)
                guard status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw TopicRequestError.worktreeHasChanges(worktree.path)
                }
            default:
                continue
            }
        }
    }

    /// `windows` are the live Windows of the tmux server whose Sessions may use the Worktree.
    public static func removeMerged(_ worktree: TopicPlan.WorktreeSpec, paths: MuxifyPaths,
                              windows: [TmuxWindow], panes: [TmuxPane] = []) throws {
        let folder = Folder.local(worktree.path)
        guard isInside(folder, paths: paths) else { throw Failure.notMuxifys }
        guard isMerged(worktree) else { throw Failure.notMerged }
        guard !windows.contains(where: { $0.folders.contains(where: folder.contains) }),
              !panes.contains(where: { folder.contains(.local($0.path)) }) else { throw Failure.inUse }
        try check([.removeMergedWorktree(worktree)])
        _ = try Shell.run(GitBinary.shared.executable, ["worktree", "remove", worktree.path], directory: worktree.repositoryPath)
    }

    public static func removeClean(_ worktree: TopicPlan.WorktreeSpec, paths: MuxifyPaths, windows: [TmuxWindow], panes: [TmuxPane] = []) throws {
        let folder = Folder.local(worktree.path)
        guard isInside(folder, paths: paths) else { throw Failure.notMuxifys }
        guard !windows.contains(where: { $0.folders.contains(where: folder.contains) }),
              !panes.contains(where: { folder.contains(.local($0.path)) }) else { throw Failure.inUse }
        try check([.removeCleanWorktree(worktree)])
        _ = try Shell.run(GitBinary.shared.executable, ["worktree", "remove", worktree.path], directory: worktree.repositoryPath)
    }

    private enum Failure: Error, CustomStringConvertible {
        case notMuxifys, notMerged, inUse
        public var description: String {
            switch self {
            case .notMuxifys: return "The worktree is not in Muxify's worktrees folder. The worktree was kept."
            case .notMerged: return "The worktree branch is not merged into the main working copy. The worktree was kept."
            case .inUse: return "A live Session uses the worktree. The worktree was kept."
            }
        }
    }
}

extension TmuxWindow {
    /// The folders the Window's Pane and its Session work in. Topics are local, so both resolve on this Mac.
    var folders: [Folder] { [.local(path), .local(sessionPath)] }
}
