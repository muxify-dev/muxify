import Foundation
import MuxifyCore
import Observation

/// What the Git Views of each Environment last read, made once for the app: each App Window's Git Views use their
/// Environment's (ADR 0122).
@MainActor
final class GitReadCaches {
    private var caches: [String?: GitReadCache] = [:]

    /// Nonisolated, for the store's default argument.
    nonisolated init() {}

    /// The Local Environment's when `environment` is nil, else the Remote Environment's of that name.
    func cache(for environment: String?) -> GitReadCache {
        if let cache = caches[environment] { return cache }
        let cache = GitReadCache()
        caches[environment] = cache
        return cache
    }
}

/// What the Git Views of one Environment last read, shared by every Window and App Window, so a Git View opens on what any
/// of them read before its own reads answer (ADR 0122). Branches, Stashes and the branches' histories are kept for the
/// repository, by its common git directory; Changes, History and the later reads for each Worktree, by its root; and the
/// diffs parsed and highlighted by their request's id. Each read is kept with the App Window that read it, whose reads go
/// when its link is made again. In memory only: at most 8 repositories and about 100 diffs, the least recently used going
/// first.
@MainActor @Observable
final class GitReadCache {
    static let repositoryLimit = 8
    static let diffLimit = 100
    /// The branches' histories kept for each repository, as a Git View kept them before they were shared.
    static let branchLogLimit = 50

    /// A Worktree, and the repository it is of: what the reads are kept by.
    struct Location: Hashable {
        let root: String
        /// The common git directory, the same from every Worktree; the root for an answer of an older Host Server, which
        /// has none.
        let repository: String

        init(_ changes: GitChangesPart) {
            root = changes.root
            repository = changes.commonDirectory.isEmpty ? changes.root : changes.commonDirectory
        }
    }

    /// The parts of a Worktree's read and the later reads' answers, each nil when not read.
    struct Parts {
        var changes: GitChangesPart?
        var branches: GitBranchesPart?
        var history: GitLog?
        var stashes: GitStashesPart?
        var untracked: GitUntrackedLines?
        var divergence: GitDivergence?
    }

    /// A read, with the App Window whose Git View read it.
    private struct Kept<Value> {
        var value: Value
        let owner: ObjectIdentifier?
    }

    private struct Worktree {
        var changes: Kept<GitChangesPart>?
        var history: Kept<GitLog>?
        var untracked: Kept<GitUntrackedLines>?
        var divergence: Kept<GitDivergence>?
    }

    private struct Repository {
        var branches: Kept<GitBranchesPart>?
        var stashes: Kept<GitStashesPart>?
        var worktrees: [String: Worktree] = [:]
    }

    private struct Diff {
        let content: GitView.Content
        let repository: String
        let owner: ObjectIdentifier?
    }

    @ObservationIgnored private var repositories: [String: Repository] = [:]
    /// The repositories kept, the least recently used first.
    @ObservationIgnored private var repositoryOrder: [String] = []
    /// The last Worktree read from each folder.
    @ObservationIgnored private var folders: [String: Kept<Location>] = [:]
    @ObservationIgnored private var diffs: [String: Diff] = [:]
    /// The diffs kept, the least recently used first.
    @ObservationIgnored private var diffOrder: [String] = []
    /// Each repository's branches' histories, with the commit each branch was at, by the branch's name. Observed: the
    /// lists read them.
    private var branchLogs: [String: [String: Kept<(sha: String, log: GitLog)>]] = [:]
    /// The Git Views that use these reads, which show what another one of their Worktree reads.
    private let gitViews = NSHashTable<GitView>.weakObjects()

    func add(_ gitView: GitView) {
        gitViews.add(gitView)
    }

    /// The Worktree last read from the folder, before git answers for it.
    func location(of folder: String) -> Location? {
        folders[folder]?.value
    }

    /// What is kept for the Worktree: its own parts, and its repository's.
    func parts(at location: Location) -> Parts {
        guard let repository = repositories[location.repository] else { return Parts() }
        used(location.repository)
        let worktree = repository.worktrees[location.root]
        return Parts(changes: worktree?.changes?.value, branches: repository.branches?.value, history: worktree?.history?.value,
                     stashes: repository.stashes?.value, untracked: worktree?.untracked?.value,
                     divergence: worktree?.divergence?.value)
    }

    /// Keeps what a Git View on the folder read, in place of what was kept, and shows it in each other Git View open on the
    /// Worktree.
    func keep(_ parts: Parts, at location: Location, for folder: String, from gitView: GitView) {
        let owner = gitView.owner
        func kept<Value>(_ value: Value?, else old: Kept<Value>?) -> Kept<Value>? {
            value.map { Kept(value: $0, owner: owner) } ?? old
        }
        var repository = repositories[location.repository] ?? Repository()
        var worktree = repository.worktrees[location.root] ?? Worktree()
        worktree.changes = kept(parts.changes, else: worktree.changes)
        worktree.history = kept(parts.history, else: worktree.history)
        worktree.untracked = kept(parts.untracked, else: worktree.untracked)
        worktree.divergence = kept(parts.divergence, else: worktree.divergence)
        repository.branches = kept(parts.branches, else: repository.branches)
        repository.stashes = kept(parts.stashes, else: repository.stashes)
        repository.worktrees[location.root] = worktree
        repositories[location.repository] = repository
        folders[folder] = Kept(value: location, owner: owner)
        used(location.repository)
        for other in gitViews.allObjects where other !== gitView && other.isOpen && other.isCurrent && other.location == location {
            other.show(shared: parts)
        }
    }

    /// A branch's history kept for the repository, with the commit the branch was at when it was read.
    func branchLog(of branch: String, in repository: String) -> (sha: String, log: GitLog)? {
        branchLogs[repository]?[branch]?.value
    }

    func keep(_ log: GitLog, of branch: GitBranch, in repository: String, from gitView: GitView) {
        var logs = branchLogs[repository] ?? [:]
        if logs.count >= Self.branchLogLimit { logs.removeAll() }
        logs[branch.name] = Kept(value: (branch.sha, log), owner: gitView.owner)
        branchLogs[repository] = logs
        used(repository)
    }

    /// A diff kept by its key, which `keep(_:as:in:from:)` was given.
    func diff(_ key: String) -> GitView.Content? {
        guard let diff = diffs[key] else { return nil }
        usedDiff(key)
        return diff.content
    }

    func keep(_ content: GitView.Content, as key: String, in repository: String, from owner: ObjectIdentifier?) {
        diffs[key] = Diff(content: content, repository: repository, owner: owner)
        usedDiff(key)
        if diffOrder.count > Self.diffLimit { diffs[diffOrder.removeFirst()] = nil }
    }

    /// The App Window's link to the Environment is made again, or it moves to another one: what its Git Views read here
    /// may be another server's, so it goes.
    func drop(readBy owner: ObjectIdentifier) {
        func mine<Value>(_ kept: Kept<Value>?) -> Kept<Value>? { kept?.owner == owner ? nil : kept }
        for (key, var repository) in repositories {
            repository.branches = mine(repository.branches)
            repository.stashes = mine(repository.stashes)
            for (root, var worktree) in repository.worktrees {
                worktree.changes = mine(worktree.changes)
                worktree.history = mine(worktree.history)
                worktree.untracked = mine(worktree.untracked)
                worktree.divergence = mine(worktree.divergence)
                repository.worktrees[root] = worktree
            }
            repositories[key] = repository
        }
        folders = folders.filter { $0.value.owner != owner }
        diffs = diffs.filter { $0.value.owner != owner }
        diffOrder.removeAll { diffs[$0] == nil }
        branchLogs = branchLogs.mapValues { $0.filter { $0.value.owner != owner } }
    }

    /// The repository was used now: the least recently used one goes, with all that is kept for it, past the limit.
    private func used(_ repository: String) {
        repositoryOrder.removeAll { $0 == repository }
        repositoryOrder.append(repository)
        guard repositoryOrder.count > Self.repositoryLimit else { return }
        let dropped = repositoryOrder.removeFirst()
        repositories[dropped] = nil
        branchLogs[dropped] = nil
        folders = folders.filter { $0.value.value.repository != dropped }
        diffs = diffs.filter { $0.value.repository != dropped }
        diffOrder.removeAll { diffs[$0] == nil }
    }

    private func usedDiff(_ key: String) {
        diffOrder.removeAll { $0 == key }
        diffOrder.append(key)
    }
}
