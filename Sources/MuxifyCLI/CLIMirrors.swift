import MuxifyCore

extension EnvironmentCommand {
    /// The verbs that send this request (ADR 0039). No default, so a new request does not compile until it names
    /// its verbs.
    var mirror: CLIMirror {
        switch self {
        case .list: .verb(.topicList)
        case .environmentShow: .verb(.environmentShow)
        case .show: .verbs([.topicOpen, .topicShow, .topicStatus, .topicDiff, .topicExec])
        case .create: .verb(.topicNew)
        case .addSession: .verb(.topicAddSession)
        case .settle: .verb(.topicSettle)
        case .forget: .verb(.topicForget)
        case .forgetSettled: .verb(.topicForgetSettled)
        case .move: .verbs([.windowMove, .sessionMove, .windowRemoveFromTopic])
        case .removeFromTopic, .removeAndKill: .verb(.sessionRemoveFromTopic)
        case .rename: .verb(.topicRename)
        case .reopen: .verb(.topicReopen)
        case .startFresh: .verb(.topicStartFresh)
        case .moveSession: .verb(.sessionMove)
        case .sortSessions: .verb(.topicSortSessions)
        case .note: .verb(.topicNote)
        case .newWindow: .verb(.windowNew)
        case .newSession: .verb(.sessionNew)
        case .renameSession: .verb(.sessionRename)
        case .renameWindow: .verb(.windowRename)
        case .moveWindow: .verb(.windowMove)
        case .zoomPane: .verb(.windowZoom)
        case .killPane: .verb(.paneKill)
        case .killWindow: .verb(.windowKill)
        case .killSession: .verb(.sessionKill)
        case .editTabs: .noMirror("A client's edits of the Tabs that it shows, by their ids: `muxify browser` opens and closes Tabs (ADR 0148).")
        case .pin: .verb(.topicPin)
        case .unpin: .verb(.topicUnpin)
        case .moveCard: .verb(.topicMove)
        case .moveBenchLine: .verb(.boardBenchLine)
        case .putCard: .noMirror("A peer's request, for a key on the scale that every Host shares: the CLI moves a card next to another card (ADR 0139).")
        case .chooseUnbenched: .verb(.topicChooseUnbenched)
        case .replaceFromBench: .verb(.topicReplaceFromBench)
        case .unbenchTopic: .verb(.topicUnbench)
        case .benchTopic: .verb(.topicBench)
        case .chooseInPlay, .makeGuest, .fillOpenPlace: .noMirror("An older client's request: its verbs are aliases that CLIVerbs refuses or maps (ADR 0106).")
        case .markRead(let change, let scope): .verb(.markRead(change, scope: scope))
        case .markAllRead: .verb(.markAllRead)
        case .createWorktree: .verb(.worktreeCreate)
        case .removeWorktree: .verb(.worktreeRemove)
        case .listWorktrees: .verb(.worktreeList)
        }
    }
}
