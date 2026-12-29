import MuxifyCore

/// The machine where a placing Action or a folder row of Go to… puts the new thing (ADR 0150, ADR 0151). A pick lasts until the Command Palette closes.
struct PaletteTarget: Equatable {
    private(set) var picked: String?

    /// The picked machine, else Local, else the first shown one. `shown` is in the Environment menu's order and never
    /// empty: the Active Environment is always shown.
    func machine(in shown: [PaletteMachine]) -> PaletteMachine {
        shown.first { $0.environment.name == picked } ?? shown.first { $0.environment.isLocal } ?? shown[0]
    }

    mutating func pick(_ index: Int, in shown: [PaletteMachine]) {
        guard shown.indices.contains(index) else { return }
        picked = shown[index].environment.name
    }
}

/// The row of machine buttons, one for each shown Environment: what it draws, and which buttons a click or ⌥1–⌥9 can press.
struct MachineButtons: Equatable {
    /// In the Environment menu's order.
    let machines: [CardEnvironment]
    /// The machine with ✓: where ↩ goes. Nil on a Command.
    let marked: String?
    /// The machines that can be picked; empty while the row is locked.
    let live: Set<String>
}

extension PaletteFlow {
    /// What a step of a placing Action needs from the Target's Host; nil in every other step.
    var placingFeature: EnvironmentFeatures? {
        switch self {
        case .text(.newTopic): return .topics
        case .newWorktree, .text(.worktreeName): return .worktrees
        case .worktreeStart(let draft):
            if case .newWorktree = draft.purpose { return .worktrees }
            return nil
        default: return nil
        }
    }

    /// Whether the step has the machine buttons: the first step of a placing Action.
    var picksMachine: Bool {
        switch self {
        case .text(.newTopic), .newWorktree: true
        default: false
        }
    }
}

extension CommandPalette {
    /// Every shown Environment, in the Environment menu's order.
    var machines: [PaletteMachine] { store?.paletteMachines ?? [] }

    /// The grey name of a row of the machine `name`, as in Go to…: a Host's, while more than one machine is shown, and
    /// that of a machine that is no longer shown.
    func hostName(of name: String, in machines: [PaletteMachine]) -> String? {
        guard let machine = machines.first(where: { $0.environment.name == name }) else { return name }
        return machines.count > 1 ? machine.environment.shownName : nil
    }

    func hostFields(of name: String, in machines: [PaletteMachine]) -> [SearchField] {
        hostName(of: name, in: machines).map { [.detail($0)] } ?? []
    }

    /// What a row's id ends with: an id is unique only on its machine, so a row of another one than the App Window's
    /// names it.
    func idSuffix(of name: String) -> String {
        name == store?.environmentName ? "" : "-on-" + name
    }

    /// Whether the palette lists folders where ↩ starts a Session.
    private var listsFolders: Bool { current != nil && selection.contains(.sessions) }

    /// Nil with one shown Environment, and in a step that picks no machine. In Go to… they follow the highlighted row: only
    /// a folder can start on more than one machine, so every other row locks them.
    var machineButtons: MachineButtons? {
        guard flow?.picksMachine == true || listsFolders, case let machines = machines, machines.count > 1 else { return nil }
        let environments = machines.map(\.environment)
        guard flow == nil, let item = selected(in: results)?.pick.payload else {
            return MachineButtons(machines: environments, marked: target.machine(in: machines).environment.name, live: Set(environments.map(\.name)))
        }
        switch item.ref {
        case .command, .choice:
            return MachineButtons(machines: environments, marked: nil, live: [])
        case .topic, .session, .boardSession, .window, .agent:
            return MachineButtons(machines: environments, marked: machineName(of: item), live: [])
        case .sessionPath(let folder):
            let having = resultsGoTo?.machines(withFolder: folder.name, rules: current?.rules ?? .standard) ?? []
            let live = machines.filter { $0.canTake(folder.name, has: having.contains($0.environment.name)) }
            return MachineButtons(machines: environments, marked: machineName(of: item), live: Set(live.map(\.environment.name)))
        }
    }

    /// The machine of a row of Go to…: a row of the App Window's own machine names none.
    private func machineName(of item: PaletteItem) -> String? { item.machine ?? store?.environmentName }

    /// Where the step's new thing goes: the Target, or in a later step the machine that its first step chose. Nil when
    /// the step makes nothing, or when that machine is no longer shown.
    var placingMachine: PaletteMachine? {
        switch flow {
        case .text(.newTopic), .newWorktree:
            guard case let machines = machines, !machines.isEmpty else { return nil }
            return target.machine(in: machines)
        case .text(.worktreeName(_, let name)): return machine(named: name)
        case .worktreeStart(let draft):
            guard case .newWorktree(_, let name) = draft.purpose else { return nil }
            return machine(named: name)
        default: return nil
        }
    }

    private func machine(named name: String) -> PaletteMachine? { machines.first { $0.environment.name == name } }

    /// Why ↩ makes nothing now. With one shown Environment, its own request says it, as before.
    var placingRefusal: String? {
        guard let feature = flow?.placingFeature else { return nil }
        guard let machine = placingMachine else { return "That machine is not shown now." }
        return machines.count > 1 ? machine.refusal(for: feature) : nil
    }

    /// What the note under a placing step says before the step's own words.
    var placingNote: String? {
        if let placingFailure { return placingFailure }
        guard flow?.placingFeature != nil else { return nil }
        if let placingRefusal { return placingRefusal }
        guard let machine = placingMachine else { return nil }
        if isPlacing { return "Making it on \(machine.environment.name)…" }
        if case .newWorktree = flow, machine.isReadingFolders, machine.sessionPaths.isEmpty {
            return "Reading the folders of \(machine.environment.name)…"
        }
        return nil
    }

    /// What the note under Go to… says: why the Target's folders, or this one of them, are missing, then where ↩ starts a Session.
    var folderNote: String? {
        guard listsFolders, case let machines = machines, machines.count > 1 else { return nil }
        if isPlacing { return "Starting the Session…" }
        let target = target.machine(in: machines)
        var start: String?, isElsewhere = false
        if let item = selected(in: results)?.pick.payload, case .sessionPath = item.ref,
           let machine = machines.first(where: { $0.environment.name == machineName(of: item) }) {
            start = machine.startRefusal ?? "↩ starts a Session on \(machine.environment.name)."
            // The user picked the Target, and the row did not go there.
            isElsewhere = machine.environment.name != target.environment.name && self.target.picked == target.environment.name
        }
        let missing = target.sessionPaths.isEmpty || isElsewhere
            ? target.startRefusal ?? (target.isReadingFolders ? "Reading the folders of \(target.environment.name)…" : nil) : nil
        let notes = [missing, start == missing ? nil : start].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Picks the machine of button `index`. On a folder row, the highlight stays on that folder, whose row can be another
    /// one now. A button that is not live picks nothing, and the note says why.
    func pickMachine(_ index: Int) {
        guard !isPlacing, let buttons = machineButtons, buttons.machines.indices.contains(index) else { return }
        let name = buttons.machines[index].name
        let row = flow == nil ? selected(in: results) : nil
        guard buttons.live.contains(name) else {
            lockedPress = row.flatMap { row in lockReason(of: row, on: name).map { LockedPress(row: row.id, reason: $0) } }
            return
        }
        target.pick(index, in: machines)
        selectedID = row?.folderName.flatMap { folder in results.rows.first { $0.folderName == folder }?.id }
        placingFailure = nil
        forgetLockNote()
    }

    /// Why the machine `name` cannot be picked on `row`.
    private func lockReason(of row: PickRow<PaletteItem>, on name: String) -> String? {
        guard let item = row.pick.payload else { return nil }
        switch item.ref {
        case .command, .choice: return "A Command that needs a machine asks for it in its own step."
        case .topic, .session, .boardSession, .window, .agent:
            return machineName(of: item).map { "\(row.title.text) is on \($0). ↩ goes there." }
        case .sessionPath(let folder):
            guard let machine = machine(named: name) else { return nil }
            if let refusal = machine.startRefusal { return refusal }
            if machine.runs(folder.name) { return "\(folder.name) already runs on \(name)." }
            // The palette's `show` rules can leave out the kind that the folder is there.
            let has = SessionChoice.launches(in: machine.sessionPaths).contains { $0.name == folder.name }
            return has ? "This list hides the folder \(folder.name) of \(name)." : "\(name) has no folder \(folder.name)."
        }
    }

    /// ⌥1–⌥9 while the machine buttons show. They take every one of these keys: one with no button would else reach the
    /// App Window behind the palette.
    func handleMachineKey(_ trigger: KeyTrigger) -> Bool {
        guard let index = Self.machineDigits.firstIndex(of: trigger), machineButtons != nil else { return false }
        pickMachine(index)
        return true
    }

    private static let machineDigits = (1...9).map { KeyTrigger(modifiers: .option, key: .character(Character("\($0)"))) }
}

private extension PaletteMachine {
    /// Whether a row of `folder` can go here. A machine that does not say yet what it has keeps its button: one that is
    /// not connected, and one that still reads its folders.
    func canTake(_ folder: String, has: Bool) -> Bool {
        startRefusal == nil ? has || (isReadingFolders && !runs(folder)) : connectionRefusal != nil
    }

    func runs(_ session: String) -> Bool { windows.contains { $0.sessionName == session } }
}

extension PickRow where Payload == PaletteItem {
    /// The name of the folder whose row it is in Go to….
    var folderName: String? {
        guard case .sessionPath(let folder)? = pick.payload?.ref else { return nil }
        return folder.name
    }
}
