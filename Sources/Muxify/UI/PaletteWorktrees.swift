import AppKit
import MuxifyCore
import Observation

/// Remove Worktree: the Muxify Worktrees of every shown machine, read when the step opens (ADR 0062, ADR 0153).
@MainActor @Observable
final class RemoveWorktreeDraft {
    enum Rows {
        case loading
        case failed(String)
        case ready([MuxifyWorktreeSummary])
    }
    /// Each machine loads and fails alone. One that answers goes to the end, so its rows come below those that show.
    var rows: [OnMachine<Rows>] = []
}

extension CommandPalette {
    /// New Worktree's first step: each checkout of a repository on the Target, with the repository of the current Pane first.
    func newWorktreeRows(query: String, rules: PickRules) -> PickList<PaletteItem> {
        guard let store, let machine = placingMachine else { return .empty }
        let choices = SessionChoice.launches(in: machine.sessionPaths).filter { $0.worktree != nil }
        let selected = machine.environment.name == store.environmentName ? store.selectedWindow : nil
        let current = selected.flatMap { window in SessionChoice.containing(store.folders.folder(window.path), in: store.sessionPaths) }
        func row(_ choice: SessionChoice) -> PickCandidate<PaletteItem> {
            PickCandidate(id: choice.id, kind: choice.isWorktree ? .worktree : .sessionPath, symbol: "□", title: choice.displayName,
                          fields: [.detail(choice.directory.path)] + choice.nameFields,
                          pick: .available(PaletteItem(ref: .choice(.sessionPath(choice)))))
        }
        let first = choices.filter { $0.sessionPath.folder == current?.sessionPath.folder }
        let rest = choices.filter { $0.sessionPath.folder != current?.sessionPath.folder }
        return FuzzyRanker.list([PickSectionInput(id: "current", rule: .ranked(showsWhenEmpty: true), candidates: first.map(row)),
                                 PickSectionInput(id: "checkouts", rule: .ranked(showsWhenEmpty: true), candidates: rest.map(row))],
                                query: FuzzyQuery(query), rules: rules)
    }

    /// Remove Worktree's first step: one row for each Muxify Worktree, with its branch, folder and state.
    func removeWorktreeRows(_ draft: RemoveWorktreeDraft, query: String, rules: PickRules) -> PickList<PaletteItem> {
        let machines = machines
        let rows = draft.rows.flatMap { list -> [PickCandidate<PaletteItem>] in
            guard case .ready(let worktrees) = list.value else { return [] }
            return worktrees.map { worktree in
                PickCandidate(id: "muxify-worktree-" + worktree.id + idSuffix(of: list.machine), kind: .muxifyWorktree, title: worktree.name,
                              machine: hostName(of: list.machine, in: machines), fields: [.detail(worktree.branch + " · " + worktree.path)],
                              trailing: worktree.topic.map { worktree.state.rawValue + " · " + $0 } ?? worktree.state.rawValue,
                              pick: .available(PaletteItem(ref: .choice(.muxifyWorktree(OnMachine(machine: list.machine, value: worktree.id))))))
            }
        }
        return FuzzyRanker.list([PickSectionInput(id: "worktrees", rule: .ranked(showsWhenEmpty: true), candidates: rows)],
                                query: FuzzyQuery(query), rules: rules)
    }

    /// Why a machine's Worktrees are missing, then what the lists that came say together.
    func removeWorktreeNote(_ draft: RemoveWorktreeDraft) -> String? {
        let several = machines.count > 1
        var notes = store?.reach(.worktrees).leftOut.map(\.sentence) ?? []
        var loading: [String] = [], empty = 0
        for list in draft.rows {
            switch list.value {
            case .loading: loading.append(list.machine)
            case .failed(let message): notes.append(several ? "\(list.machine): \(message)" : message)
            case .ready(let worktrees): if worktrees.isEmpty { empty += 1 }
            }
        }
        if !loading.isEmpty {
            let machines = loading.count == draft.rows.count ? "" : " of " + loading.formatted()
            notes.append("Reading the Muxify Worktrees\(machines)…")
        }
        if !draft.rows.isEmpty, empty == draft.rows.count { notes.append("Muxify made no Worktree here yet.") }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// The confirm step of Remove Worktree: what goes, what stays, the Sessions that ⌘↩ stops, and Force.
    func removeWorktreeConfirmationRows(_ worktree: MuxifyWorktreeSummary, draft: PaletteConfirmation) -> [PickCandidate<PaletteItem>] {
        var rows: [PickCandidate<PaletteItem>] = [
            PickCandidate(id: "remove-folder", kind: .command, title: "Remove \(worktree.path)",
                          fields: [.detail("After the project's preDelete hooks. The branch \(worktree.branch) stays.")], pick: .blocked(reason: "Removes")),
        ]
        for name in worktree.sessions {
            rows.append(PickCandidate(id: "session-" + name, kind: .session, title: name, pick: .blocked(reason: "Uses it · ⌘↩ stops it")))
        }
        if let topic = worktree.topic {
            rows.append(PickCandidate(id: "topic", kind: .topic, title: topic, pick: .blocked(reason: "Forgets its Sessions there")))
        }
        let detail = switch worktree.state {
        case .dirty: "It has changes, which only Force removes."
        case .missing: "Its folder is gone already."
        case .clean: "Force also removes it when a preDelete hook fails."
        }
        rows.append(PickCandidate(id: "force", kind: .command, title: "Force", fields: [.detail(detail)],
                                  trailing: draft.force ? "On" : "Off", pick: .available(PaletteItem(ref: .choice(.force)))))
        return rows
    }

    /// Asks each machine that serves Worktrees and has no list yet, now and each time a machine connects while the
    /// step lives. An answer goes to the draft also while the confirm step shows, so ⌫ goes back to the full list.
    func loadRemoveWorktrees(_ draft: RemoveWorktreeDraft) {
        guard let store else { return }
        let names = withObservationTracking {
            store.reach(.worktrees).machines.map(\.environment.name)
        } onChange: { [weak self, weak draft] in
            Task { @MainActor in
                if let self, let draft { self.loadRemoveWorktrees(draft) }
            }
        }
        for name in names where !draft.rows.contains(where: { $0.machine == name }) {
            draft.rows.append(OnMachine(machine: name, value: .loading))
            Task {
                let rows: RemoveWorktreeDraft.Rows = switch await store.listWorktrees(on: name) {
                case .success(let worktrees): .ready(worktrees)
                case .failure(let failure): .failed(failure.message)
                }
                draft.rows.removeAll { $0.machine == name }
                draft.rows.append(OnMachine(machine: name, value: rows))
            }
        }
    }

    /// The branches of New Worktree's start step, read with git on the Environment's machine.
    func loadNewWorktreeStarts(_ draft: WorktreeStartDraft) {
        guard let store, let worktree = draft.choice.worktree, case .newWorktree(_, let machine) = draft.purpose else { return }
        let token = invocation
        Task {
            let result = await store.newWorktreeStarts(from: worktree.folder.path, on: machine)
            guard self.invocation == token else { return }
            switch result {
            case .success(let starts): draft.starts = .ready(starts)
            case .failure(let failure): draft.starts = .failed(failure.message)
            }
        }
    }
}
