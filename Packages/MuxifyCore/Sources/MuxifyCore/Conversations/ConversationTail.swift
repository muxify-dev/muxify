import Foundation

/// One Transcript file, followed as the Agent writes it. It keeps the byte offset, the decoder and every Entry and Marker
/// in memory, hears appends through `FolderWatcher` on the file's folder and, on a Mac, through the file itself, and
/// decodes only the new bytes. Every
/// subscriber of the file shares it (see `ConversationFeed`), so the file is read once however many clients watch it.
///
/// All state lives on the tail's own queue. `sync` gives a closure the tail's contents there, and `observe` runs a handler
/// there after each change.
final class ConversationTail: @unchecked Sendable {
    /// What a read of new bytes, or of new sub-agent threads, changed.
    struct Change: Equatable {
        /// Entries that were sent already and now have a sub-agent thread.
        var rewritten: [Int] = []
        /// The file got shorter, so the tail read it again from the start.
        var restarted = false
        /// The whole list of the conversation's sub-agents, when any value in it changed.
        var subagents: [Subagent]?
        /// The whole list of the background tasks that run, when it or the sub-agents' list changed.
        var tasks: [BackgroundTask]?
        /// The running sub-agents of the Pane's Agent whose activity is new or changed, for a client without `subagents`.
        var activity: [ThreadActivity] = []
        var turns: [TurnSpan] = []
        /// `continuedAt` changed.
        var continued = false
        fileprivate(set) var revision = 0
        var isEmpty: Bool { rewritten.isEmpty && !restarted && !grew && subagents == nil && tasks == nil && activity.isEmpty && turns.isEmpty && !continued }
        fileprivate var grew = false
    }

    let file: URL
    let kind: AgentKind
    private let queue: DispatchQueue
    /// Called each time the file is opened to read it. A test counts these.
    private let opened: @Sendable () -> Void
    private var decoder: TranscriptDecoder
    private var threads: SubagentThreads
    /// Nil for a Claude sub-agent's own Transcript: the ledger of its session's Transcript follows it.
    private var ledger: SubagentLedger?
    /// A read of the sub-agents' files is queued after the read of this file.
    private var subagentsQueued = false
    /// Makes the list again when a Monitor's deadline passes.
    private var deadline: DispatchWorkItem?
    private var offset: UInt64 = 0
    private var watcher: FolderWatcher?
    #if canImport(Darwin)
    /// The file's own writes, and the inode they come from. FSEvents tells of appends to a file that its writer keeps
    /// open only when the writer closes it, and Codex keeps its rollout open for the whole session.
    private var fileSource: DispatchSourceFileSystemObject?
    private var heardInode: UInt64?
    #endif
    private var stopped = false
    private var observers: [Int: (Change) -> Void] = [:]
    private var nextObserver = 0
    private(set) var revision = 0

    /// Where Claude Code keeps the output files of tasks (`TranscriptRoots.claudeTasks`), if it is known.
    private let claudeTasks: URL?

    init(file: URL, kind: AgentKind, claudeTasks: URL? = nil, opened: @escaping @Sendable () -> Void = {}) {
        self.file = file
        self.kind = kind
        self.claudeTasks = claudeTasks
        self.opened = opened
        queue = DispatchQueue(label: "dev.muxify.conversation-tail")
        decoder = TranscriptDecoder(kind: kind, collectTurnUpdates: true, collectTasks: true)
        threads = SubagentThreads(kind: kind, transcript: file)
        ledger = Self.newLedger(file: file, kind: kind, claudeTasks: claudeTasks)
    }

    private static func newLedger(file: URL, kind: AgentKind, claudeTasks: URL?) -> SubagentLedger? {
        guard !(kind == .claude && SubagentThreads.isClaudeThread(file)) else { return nil }
        // `<project>/<session>.jsonl` has its tasks in `<project>/<session>/tasks` below Claude Code's task folder.
        let tasks = kind == .claude ? claudeTasks.map {
            $0.appendingPathComponent(file.deletingLastPathComponent().lastPathComponent)
                .appendingPathComponent(file.deletingPathExtension().lastPathComponent).appendingPathComponent("tasks")
        } : nil
        return SubagentLedger(tasksFolder: tasks)
    }

    /// Reads the file, then follows it. Observers added after this see the file as it was read.
    func start() {
        queue.async { [self] in
            guard !stopped else { return }
            watcher = FolderWatcher(queue: queue) { [weak self] in self?.update() }
            update()
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            deadline?.cancel()
            deadline = nil
            watcher?.stop()
            watcher = nil
            #if canImport(Darwin)
            fileSource?.cancel()
            fileSource = nil
            #endif
            observers = [:]
        }
    }

    /// Runs `body` on the tail's queue, after what was queued before: the first read, if it is not done.
    func sync<T>(_ body: (ConversationTail) throws -> T) rethrows -> T { try queue.sync { try body(self) } }

    /// Every Entry and Marker so far. On the tail's queue.
    var entries: [Entry] { decoder.entries }
    var markers: [Marker] { decoder.markers }

    /// On the tail's queue.
    func turns<S: Sequence>(touching entries: S) -> [TurnSpan] where S.Element == Entry {
        Set(entries.map(\.turn)).sorted().compactMap { decoder.turns[$0] }
    }

    var runningTurn: TurnSpan? { decoder.runningTurn }

    /// When the conversation last went on under another id, if it did. On the tail's queue.
    var continuedAt: Date? { decoder.continuedAt }

    /// Every sub-agent of the conversation at every depth, as the Host's rule says it stands. On the tail's queue.
    var subagents: [Subagent] { ledger?.list ?? [] }

    /// The background shells and Monitors that run now. On the tail's queue.
    var tasks: [BackgroundTask] { ledger?.tasks ?? [] }

    /// The activity of each running sub-agent of the Pane's Agent so far, for a client without `subagents`. On the tail's queue.
    var threadActivity: [ThreadActivity] { ledger?.threadActivity ?? [] }

    /// Calls `handler`, on the tail's queue, after each change. Returns what `stopObserving` takes.
    func observe(_ handler: @escaping (Change) -> Void) -> Int {
        queue.sync {
            nextObserver += 1
            observers[nextObserver] = handler
            return nextObserver
        }
    }

    func stopObserving(_ observer: Int) {
        queue.async { [self] in observers[observer] = nil }
    }

    /// Reads what the file and its sub-agent folder gained, and tells the observers.
    private func update() {
        guard !stopped else { return }
        let continuedAt = decoder.continuedAt
        let restarted = rewindIfShorter()
        readNewBytes()
        // A watch of new folders reads once more, so a file made before the watch began is not missed.
        if watcher?.watch(watchedFolders()) == true { readNewBytes() }
        if hearFile() { readNewBytes() }
        var change = Change(restarted: restarted, turns: decoder.takeTurnUpdates())
        change.continued = decoder.continuedAt != continuedAt
        change.grew = decoder.entries.count > announcedEntries || decoder.markers.count > announcedMarkers
        for (index, found) in threads.find(startedBy: decoder.entries) {
            decoder.attach(found, toEntryAt: index)
            if index < announcedEntries && !restarted { change.rewritten.append(index) }
        }
        change.rewritten.sort()
        let tasks = decoder.takeTasks()
        if ledger != nil {
            ledger?.foldPane(entries: decoder.entries, tasks: tasks)
            queueSubagents()
        }
        announcedEntries = decoder.entries.count
        announcedMarkers = decoder.markers.count
        guard !change.isEmpty else { return }
        revision += 1
        change.revision = revision
        for handler in observers.values { handler(change) }
    }

    /// Reads the sub-agents' files after the observers heard of this file's change, so that a long first read of a session's
    /// sub-agents does not hold back the Pane's Entries. One read serves the updates queued before it runs.
    private func queueSubagents() {
        guard !subagentsQueued else { return }
        subagentsQueued = true
        queue.async { [self] in
            subagentsQueued = false
            refreshSubagents()
        }
    }

    private func refreshSubagents() {
        guard !stopped, ledger != nil else { return }
        threads.scan()
        let now = Date()
        let before = Dictionary((ledger?.threadActivity ?? []).map { ($0.thread, $0) }, uniquingKeysWith: { $1 })
        let changed = ledger?.refresh(threads: threads.found, now: now) ?? false
        let activity = (ledger?.threadActivity ?? []).filter { before[$0.thread] != $0 }
        deadline?.cancel()
        deadline = nil
        if let next = ledger?.nextDeadline {
            let work = DispatchWorkItem { [weak self] in self?.queueSubagents() }
            deadline = work
            queue.asyncAfter(deadline: .now() + max(0, next.timeIntervalSince(now)) + 0.05, execute: work)
        }
        guard changed || !activity.isEmpty else { return }
        revision += 1
        var change = Change(subagents: changed ? ledger?.list : nil, tasks: changed ? ledger?.tasks : nil, activity: activity)
        change.revision = revision
        for handler in observers.values { handler(change) }
    }

    /// How many Entries and Markers the observers were told of.
    private var announcedEntries = 0
    private var announcedMarkers = 0

    /// A file that got shorter starts again from 0, with a new decoder. Whether it did.
    private func rewindIfShorter() -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? UInt64, size < offset else { return false }
        decoder = TranscriptDecoder(kind: kind, collectTurnUpdates: true, collectTasks: true)
        threads = SubagentThreads(kind: kind, transcript: file)
        ledger = Self.newLedger(file: file, kind: kind, claudeTasks: claudeTasks)
        deadline?.cancel()
        deadline = nil
        offset = 0
        announcedEntries = 0
        announcedMarkers = 0
        return true
    }

    /// Decodes the bytes after `offset`. A file that is not there, or has no new bytes, is not opened.
    private func readNewBytes() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? UInt64, size > offset else { return }
        opened()
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
            while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
                decoder.append(chunk)
                offset += UInt64(chunk.count)
            }
        } catch {
            return
        }
        decoder.append(Data(), endOfInput: true)
    }

    /// Follows the writes to the file that is at the path now: a new file, or one that replaced it, gets a new source.
    /// Whether it began to follow one, so that the caller reads once more and misses no write made before.
    private func hearFile() -> Bool {
        #if canImport(Darwin)
        let inode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber]) as? UInt64
        guard inode != heardInode else { return false }
        fileSource?.cancel()
        fileSource = nil
        heardInode = nil
        guard let inode else { return false }
        let descriptor = open(file.path, O_EVTONLY)
        guard descriptor >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename],
                                                               queue: queue)
        source.setEventHandler { [weak self] in self?.update() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        fileSource = source
        heardInode = inode
        return true
        #else
        return false
        #endif
    }

    /// The file's folder, and below it the session folder and the folder of its sub-agents' files as each one appears: inotify
    /// hears a folder's own entries only, so each level is watched to hear the next one made.
    private func watchedFolders() -> Set<String> {
        var folders: Set<String> = [file.deletingLastPathComponent().path]
        for folder in [file.deletingPathExtension(), file.deletingPathExtension().appendingPathComponent("subagents")] {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { break }
            folders.insert(folder.path)
        }
        return folders
    }
}
