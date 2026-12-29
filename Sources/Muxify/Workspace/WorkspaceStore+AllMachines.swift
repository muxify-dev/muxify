import Foundation
import MuxifyCore

// The Commands with no single target: Mark All as Read, Forget Settled Older Than… and Remove Worktree act on every
// shown Environment (ADR 0153). With one shown, each is the same Command on that one.

/// A thing and the machine that has it. An id is unique only on its machine.
struct OnMachine<Value> {
    let machine: String
    let value: Value
}

extension OnMachine: Equatable where Value: Equatable {}

/// The shown machines, split into those a Command acts on and those it leaves out, each in the Environment menu's order.
struct CommandReach {
    struct LeftOut: Equatable {
        let machine: String
        /// Why, in words that name the machine.
        let reason: String

        /// `reason` as a sentence of a step's note.
        var sentence: String { reason.hasSuffix(".") || reason.hasSuffix("…") ? reason : reason + "." }
    }

    let machines: [PaletteMachine]
    let leftOut: [LeftOut]
}

extension WorkspaceStore {
    /// The machines that serve `feature` now. One shown machine always takes part: its own request says why it cannot.
    func reach(_ feature: EnvironmentFeatures) -> CommandReach {
        let shown = paletteMachines
        guard shown.count > 1 else { return CommandReach(machines: shown, leftOut: []) }
        var machines: [PaletteMachine] = []
        var leftOut: [CommandReach.LeftOut] = []
        for machine in shown {
            if let reason = machine.refusal(for: feature) {
                leftOut.append(CommandReach.LeftOut(machine: machine.environment.name, reason: reason))
            } else {
                machines.append(machine)
            }
        }
        return CommandReach(machines: machines, leftOut: leftOut)
    }

    /// Sends each request to its machine, all at once, and gives the answers in the order of `requests`. No failure
    /// stops another, and one alert then says each. The App Window's own request starts before this returns, so what
    /// reads `changingTopic` sees it. `visits` are the Agent Unread marks that the App Window did not write yet: they
    /// go to its own machine first, also when its request cannot start.
    @discardableResult
    func run(_ requests: [OnMachine<EnvironmentRequest>], visits: [PaneUnread] = []) -> Task<[OnMachine<EnvironmentResponse>], Never> {
        // A machine that the user hid since the step listed it is named too.
        let several = !shownEnvironments.isEmpty || requests.contains { $0.machine != environmentName }
        /// With one machine, a request that could not start stays without a message, as `perform` leaves it. A refused
        /// Worktree request says why.
        var quiet: Set<String> = []
        let pending: [OnMachine<Task<EnvironmentResponse, Never>>] = requests.map { request in
            let machine = request.machine
            if machine == environmentName {
                let (answers, answer) = AsyncStream.makeStream(of: EnvironmentResponse.self)
                let started = perform(request.value, presenting: .partOfAll { answer.yield($0); answer.finish() },
                                      before: visits.isEmpty ? [] : [.setAgentUnread(visits)])
                if !started {
                    if !visits.isEmpty { writeUnread(visits) }
                    if !several, !request.value.command.isWorktreeCommand { quiet.insert(machine) }
                }
                return OnMachine(machine: machine, value: Task {
                    for await response in answers { return response }
                    return .failed(Self.notConnected)
                })
            }
            let shown = shownEnvironments.first { $0.name == machine }
            return OnMachine(machine: machine, value: Task { [weak self] in
                guard let self, let shown else { return .failed(Self.notConnected) }
                return await self.answer(to: request.value, on: shown)
            })
        }
        return Task { [weak self] in
            var answers: [OnMachine<EnvironmentResponse>] = []
            for request in pending { answers.append(OnMachine(machine: request.machine, value: await request.value.value)) }
            self?.showFailures(of: answers.filter { !quiet.contains($0.machine) }, naming: several)
            return answers
        }
    }

    private func showFailures(of answers: [OnMachine<EnvironmentResponse>], naming: Bool) {
        let failures = answers.compactMap { answer -> OnMachine<TopicFailure>? in
            guard case .failed(let failure) = answer.value else { return nil }
            return OnMachine(machine: answer.machine, value: failure)
        }
        guard let first = failures.first else { return }
        guard naming else { return showFailedTopicRequest(first.value) }
        chosenOrder = nil
        showAlert("Could not change the Topic", failures.map { "\($0.machine): \(words(of: $0.value))" }.joined(separator: "\n"))
    }

    /// `run` for the ⌘↩ or ↩ of a confirm step: the step takes no second press while the requests run, and the palette
    /// closes, when it still shows the step, once one machine did its part.
    private func runFromStep(_ requests: [OnMachine<EnvironmentRequest>]) {
        let invocation = palette.invocation
        palette.placingInvocation = invocation
        let answers = run(requests)
        Task { [weak self] in
            let done = await answers.value.contains { if case .failed = $0.value { false } else { true } }
            guard let self, self.palette.invocation == invocation else { return }
            self.palette.placingInvocation = nil
            if done { self.palette.close() }
        }
    }

    // MARK: Mark All as Read

    /// The machines where Mark All as Read has something to change, and those it leaves out. Nil when it is not
    /// available: no machine has something Unread, or the App Window's own is busy.
    private var markAllReadPlan: (machines: [String], leftOut: [CommandReach.LeftOut])? {
        guard !changingTopic else { return nil }
        let own = readDecision(.read, in: .environment)
        guard own != .refused(.busy) else { return nil }
        let reach = reach(.topics)
        let machines = reach.machines.filter { machine in
            let decision = machine.environment.name == environmentName ? own
                : ReadPlan.decide(.read, in: .environment, records: machine.features.contains(.topics) ? machine.records : [],
                                  agents: machine.agents, windows: machine.windows, busy: false, agentsWritable: true)
            if case .change = decision { return true }
            return false
        }.map(\.environment.name)
        return machines.isEmpty ? nil : (machines, reach.leftOut)
    }

    var canMarkAllRead: Bool { markAllReadPlan != nil }

    /// The Command, the menu item and the shortcut.
    func markAllRead() {
        guard let plan = markAllReadPlan, let request = ReadPlan.Place.environment.request(.read) else { return }
        // Only the App Window's own machine has visits to write.
        let visits = plan.machines.contains(environmentName) ? takeUnwrittenVisits() : []
        run(plan.machines.map { OnMachine(machine: $0, value: request) }, visits: visits)
        if !plan.leftOut.isEmpty {
            pills.show(Pill(.explanation, title: "Marked Read", value: plan.leftOut.map(\.reason).joined(separator: " · ")))
        }
    }

    // MARK: Forget Settled Older Than…

    /// Whether a machine has a Settled Topic that the Command could forget, and the App Window's own runs no edit.
    var canForgetSettled: Bool {
        !changingTopic && reach(.topics).machines.contains { machine in
            machine.features.contains(.topics) && machine.records.contains { $0.settledAt != nil }
        }
    }

    /// The Settled Topics of every reached machine that are older than `days` days at `now`, the oldest settled first.
    func settledTopics(olderThan days: Int, now: Date) -> (topics: [OnMachine<TopicRecord>], leftOut: [CommandReach.LeftOut]) {
        let reach = reach(.topics)
        let topics = reach.machines.flatMap { machine in
            SettledAge.settled(olderThan: days, in: machine.records, now: now, calendar: .autoupdatingCurrent)
                .map { OnMachine(machine: machine.environment.name, value: $0) }
        }
        let oldest = topics.enumerated().sorted {
            ($0.element.value.settledDate ?? now, $0.offset) < ($1.element.value.settledDate ?? now, $1.offset)
        }.map(\.element)
        return (oldest, reach.leftOut)
    }

    /// Forgets the listed Topics, each on its machine, and no others there. A machine that is no longer shown fails.
    func forgetSettled(_ topics: [OnMachine<TopicRecord>], days: Int, asOf: Date) {
        let byMachine = Dictionary(grouping: topics, by: \.machine)
        runFromStep(byMachine.keys.sorted().map { machine in
            let listed = (byMachine[machine] ?? []).compactMap { SettledTopic($0.value) }
            return OnMachine(machine: machine, value: EnvironmentRequest(.forgetSettled(olderThan: days, asOf: asOf, topics: listed)))
        })
    }

    // MARK: Remove Worktree

    /// `kill` stops the Sessions that use it, as ⌘↩ asks; `force` removes it with changes or after a failed hook.
    func removeWorktree(_ worktree: OnMachine<MuxifyWorktreeSummary>, kill: Bool, force: Bool) {
        let request = EnvironmentRequest(.removeWorktree(worktree.value.id, kill: kill, force: force))
        runFromStep([OnMachine(machine: worktree.machine, value: request)])
    }
}
