import CoreServices
import Foundation
import MuxifyCore

/// The folders of a repository that change when it does: the Worktree's top folder, with its files and, in the main
/// checkout, its git directory (HEAD, index), and the common git directory, with the refs, which for a linked
/// Worktree lies outside the tree and holds the Worktree's own git directory.
struct GitWatchedRepository: Equatable {
    var root: String
    var commonDirectory: String

    init(root: String, commonDirectory: String) {
        self.root = root
        self.commonDirectory = commonDirectory
    }

    init(_ snapshot: GitSnapshot) {
        self.init(root: snapshot.root, commonDirectory: snapshot.commonDirectory)
    }

    /// Each folder once: a common git directory inside the top folder is watched with it.
    var folders: [String] {
        let root = root.hasSuffix("/") ? String(root.dropLast()) : root
        guard !commonDirectory.isEmpty, commonDirectory != root, !commonDirectory.hasPrefix(root + "/") else { return [root] }
        return [root, commonDirectory]
    }

    /// Where the changes in folders that FSEvents reported were (ADR 0122): only in the working tree when each folder is
    /// in the top folder and outside the common git directory and every `.git` folder, else in a git directory too.
    func place(of paths: [String]) -> RepositoryEvent.Place {
        func folder(_ path: String) -> String { path.hasSuffix("/") ? path : path + "/" }
        let top = folder(root), common = commonDirectory.isEmpty ? nil : folder(commonDirectory)
        let inWorkingTree = paths.map(folder).allSatisfy { path in
            path.hasPrefix(top) && !path.contains("/.git/") && !(common.map(path.hasPrefix) ?? false)
        }
        return inWorkingTree ? .workingTree : .gitDirectory
    }
}

/// Tells the Git View that its repository may have changed, so it reads it again (ADR 0072, ADR 0087). The Git View starts it while it is open and current and stops it when it
/// closes or is suspended; it debounces and spaces the reads itself. Calls come on the main thread.
protocol GitWatcher: AnyObject {
    /// Reports changes to `repository` by calling `changed` on the main thread, with where they were: nil when it does
    /// not say, as a Host's events. Started again with another repository, it watches that one instead.
    func start(_ repository: GitWatchedRepository, changed: @escaping (RepositoryEvent.Place?) -> Void)
    /// Reports nothing more until started again.
    func stop()
}

/// Watches a repository in the Local Environment with FSEvents, on its folders and everything in them: what feeds the
/// Local link's `repository` subscription. It says where each batch of changes was, from the folders FSEvents gives.
final class GitFileWatcher: GitWatcher {
    private var stream: FSEventStreamRef?
    private var watched: GitWatchedRepository?
    private var changed: ((RepositoryEvent.Place?) -> Void)?

    func start(_ repository: GitWatchedRepository, changed: @escaping (RepositoryEvent.Place?) -> Void) {
        self.changed = changed
        guard stream == nil || repository != watched else { return }
        stopStream()
        watched = repository
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<GitFileWatcher>.fromOpaque(info).takeUnretainedValue()
            let folders = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let changed = (0..<count).map { String(cString: folders[$0]) }
            // A folder to scan again, as after FSEvents dropped events, may hold a change anywhere in it.
            let rescan = (0..<count).contains { flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
            let place: RepositoryEvent.Place? = rescan ? .gitDirectory : watcher.watched?.place(of: changed)
            watcher.changed?(place)
        }
        // The Git View debounces; FSEvents only gathers what comes within 50 ms, and reports the first event at once.
        guard let stream = FSEventStreamCreate(nil, callback, &context, repository.folders as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return }
        // Events come on the main queue, where stop runs, so none comes after it.
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    func stop() {
        stopStream()
        changed = nil
    }

    private func stopStream() {
        watched = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stopStream() }
}

/// The Git View's watcher in every Environment: the `repository` subscription of the repository's top folder through
/// the store's link (ADR 0087). FSEvents feeds it for the Local Environment, the Host Server's watch for a Host. Each
/// event reports a change, the first event too.
///
/// The first event is the subscription's own probe: its later events are changes since that probe only. The Git View
/// subscribes after it read the repository, so a change between that read and the probe gives no event. The first
/// event thus reports a change that can be anywhere, and the Git View reads every part after the probe.
final class RepositoryWatcher: GitWatcher {
    typealias Watch = @MainActor (_ path: String, _ onEvent: @escaping (RepositoryEvent) -> Void) -> EnvironmentSubscription

    private let watchRepository: Watch
    private var subscription: EnvironmentSubscription?
    private var watched: GitWatchedRepository?
    private var changed: ((RepositoryEvent.Place?) -> Void)?

    init(_ watchRepository: @escaping Watch) {
        self.watchRepository = watchRepository
    }

    func start(_ repository: GitWatchedRepository, changed: @escaping (RepositoryEvent.Place?) -> Void) {
        self.changed = changed
        guard subscription == nil || repository != watched else { return }
        stopSubscription()
        watched = repository
        subscription = MainActor.assumeIsolated {
            watchRepository(repository.root) { [weak self] event in
                self?.changed?(event.changed ? event.changedIn : nil)
            }
        }
    }

    func stop() {
        stopSubscription()
        changed = nil
    }

    private func stopSubscription() {
        watched = nil
        guard let subscription else { return }
        self.subscription = nil
        MainActor.assumeIsolated { subscription.cancel() }
    }
}

/// The `repository` subscription of a folder in the Local Environment: one probe for the first event and the folders,
/// then ADR 0072's FSEvents watcher on them, and one HEAD read once it watches. Each change it hears is an event at once, with HEAD as it was
/// and where the change was (ADR 0122); HEAD is read again at most once a second, and an event follows when it moved. A folder in no repository is not watched: the
/// header reads it again when its Window's folder changes.
///
/// The folder itself is watched from the start, while the probe runs: the subscriber read the repository before it
/// subscribed, so a change during the probe, which the first event's state already holds, is still an event after it.
@MainActor
final class LocalRepositoryWatch {
    let path: String
    private let onEvent: (RepositoryEvent) -> Void
    private let files = GitFileWatcher()
    /// The folder's own watcher while the probe runs, stopped a second after `files` watches the repository's folders:
    /// FSEvents may deliver a change from before the probe after the probe ends.
    private let early = GitFileWatcher()
    private var hasStarted = false
    private var changedEarly = false
    private var head: GitHeadRead = .unknown
    private var stopped = false
    private var readingHead = false
    private var headWanted = false
    private var lastHeadRead: TimeInterval?

    init(path: String, onEvent: @escaping (RepositoryEvent) -> Void) {
        self.path = path
        self.onEvent = onEvent
    }

    func start() {
        let path = path
        early.start(GitWatchedRepository(root: path, commonDirectory: "")) { [weak self] place in
            MainActor.assumeIsolated { self?.changedWhileStarting(place) }
        }
        Task { [weak self] in
            let probe = await Task.detached(priority: .userInitiated) { GitReader().probe(path) }.value
            self?.started(probe)
        }
    }

    func stop() {
        stopped = true
        early.stop()
        files.stop()
    }

    private func started(_ probe: RepositoryProbe) {
        guard !stopped else { return }
        hasStarted = true
        guard probe.head.isRepository != nil else { return early.stop() }
        head = probe.head
        onEvent(RepositoryEvent(probe.head, changed: false))
        guard let root = probe.root else { return early.stop() }
        files.start(GitWatchedRepository(root: root, commonDirectory: probe.commonDirectory ?? "")) { [weak self] place in
            MainActor.assumeIsolated { self?.filesChanged(place) }
        }
        if changedEarly {
            changedEarly = false
            // Heard before the probe named the git directories: it may have been anywhere.
            onEvent(RepositoryEvent(head, changed: true))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated { self?.early.stop() }
        }
        // HEAD may have moved between the probe and the watcher's start, which FSEvents never reports.
        readHead()
    }

    /// A change `early` heard: held for after the first event while the probe runs, else reported as `files`' are.
    private func changedWhileStarting(_ place: RepositoryEvent.Place?) {
        if hasStarted { filesChanged(place) } else { changedEarly = true }
    }

    private func filesChanged(_ place: RepositoryEvent.Place?) {
        guard !stopped else { return }
        onEvent(RepositoryEvent(head, changed: true, changedIn: place))
        readHead()
    }

    /// One HEAD read at a time, each at least a second after the last.
    private func readHead() {
        headWanted = true
        guard !readingHead else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastHeadRead, now - lastHeadRead < 1 {
            readingHead = true
            DispatchQueue.main.asyncAfter(deadline: .now() + (1 - (now - lastHeadRead))) { [weak self] in
                MainActor.assumeIsolated {
                    self?.readingHead = false
                    self?.readHead()
                }
            }
            return
        }
        headWanted = false
        readingHead = true
        lastHeadRead = now
        let path = path
        Task { [weak self] in
            let read = await Task.detached(priority: .utility) { GitReader().head(path) }.value
            self?.didRead(read)
        }
    }

    private func didRead(_ read: GitHeadRead) {
        readingHead = false
        guard !stopped else { return }
        if read.isRepository != nil, read != head {
            head = read
            onEvent(RepositoryEvent(read, changed: true, changedIn: .gitDirectory))
        }
        if headWanted { readHead() }
    }
}
