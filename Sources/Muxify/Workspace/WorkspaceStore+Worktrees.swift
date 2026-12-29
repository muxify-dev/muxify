import MuxifyCore

// New Worktree and Remove Worktree: Muxify Worktrees with no Topic (ADR 0062). New Worktree can go to another shown
// Environment (ADR 0150), and Remove Worktree lists every shown one (ADR 0153).
extension WorkspaceStore {
    func presentNewWorktree(keepingHistory: Bool = false) {
        guard !changingTopic else { return }
        palette.begin(.newWorktree, keepingHistory: keepingHistory)
        refreshSessionPaths()
        shownEnvironments.forEach { $0.refreshSessionPaths() }
    }

    func presentRemoveWorktree(keepingHistory: Bool = false) {
        guard !changingTopic else { return }
        palette.begin(.removeWorktree(RemoveWorktreeDraft()), keepingHistory: keepingHistory)
    }

    /// Why Create Worktree, Remove Worktree and the list of Muxify Worktrees are refused, or nil when the link serves
    /// Muxify Worktrees. A Host's records are the Host CLI's alone, so a Remote App Window without its Host Server
    /// refuses them, with the reason it gives for Topics (ADR 0090).
    var worktreesRefusal: String? {
        guard !link.features.contains(.worktrees) else { return nil }
        let reason = topicsUnavailableReason?.reason ?? "its Host Server has not answered yet"
        return "Muxify Worktrees are unavailable on \(environmentName): \(reason)."
    }

    /// The Worktree `name` from the checkout of `choice`, and a No Topic Session in it that the App Window shows.
    func createWorktree(from choice: SessionChoice, name: String, start: WorktreeStart, on machine: String) {
        guard let worktree = choice.worktree else { return }
        place(.createWorktree(name: name, from: worktree.folder.path, start: start, open: true), as: .worktree, on: machine)
    }

    /// Every Muxify Worktree of `machine`, nil for the Active Environment, read where its records are.
    func listWorktrees(on machine: String? = nil) async -> Result<[MuxifyWorktreeSummary], TopicFailure> {
        let request = EnvironmentRequest(.listWorktrees(all: true, from: nil))
        let response: EnvironmentResponse?
        if let shown = shownEnvironments.first(where: { $0.name == machine }) {
            response = await shown.link.run(request, client: nil, local: service(of: shown))
        } else if machine == nil || machine == environmentName {
            if let refusal = worktreesRefusalFailure { return .failure(refusal) }
            response = await link.run(request, client: nil, local: environmentService())
        } else {
            response = nil
        }
        switch response {
        case .worktrees(let worktrees)?: return .success(worktrees)
        case .failed(let failure)?: return .failure(failure)
        case nil: return .failure(Self.notConnected)
        default: return .failure(TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "Muxify could not list the Worktrees."))
        }
    }

    /// New Worktree's start choices from the checkout at `folder`, read with git on `machine`, nil for the Active
    /// Environment.
    func newWorktreeStarts(from folder: String, on machine: String? = nil) async -> Result<[WorktreeStartChoice], TopicFailure> {
        if let shown = shownEnvironments.first(where: { $0.name == machine }) {
            return await shown.link.worktreeStarts(from: folder, local: service(of: shown)) ?? .failure(Self.notConnected)
        }
        if let refusal = worktreesRefusalFailure { return .failure(refusal) }
        return await link.worktreeStarts(from: folder, local: environmentService()) ?? .failure(Self.notConnected)
    }

    /// `worktreesRefusal` as the failure of a request that changed nothing.
    var worktreesRefusalFailure: TopicFailure? {
        worktreesRefusal.map { TopicFailure(kind: .unsupported, phase: .nothingChanged, message: $0) }
    }
}
