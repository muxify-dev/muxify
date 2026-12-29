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

    /// Empty with one shown Environment, and in a step that picks no machine.
    var machineButtons: [PaletteMachine] {
        guard flow?.picksMachine == true || listsFolders, case let machines = machines, machines.count > 1 else { return [] }
        return machines
    }

    /// Where the step's new thing goes: the Target, or in a later step the machine that its first step chose. Nil when
    /// the step makes nothing, or when that machine is no longer shown.
    var placingMachine: PaletteMachine? {
        switch flow {
        case nil where listsFolders: return target.machine(in: machines)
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

    /// What the note under Go to… says: why the Target's folders are missing, then where ↩ starts a Session.
    var folderNote: String? {
        guard listsFolders, case let machines = machines, machines.count > 1 else { return nil }
        if isPlacing { return "Starting the Session…" }
        let target = target.machine(in: machines)
        let missing = target.sessionPaths.isEmpty
            ? target.startRefusal ?? (target.isReadingFolders ? "Reading the folders of \(target.environment.name)…" : nil) : nil
        var start: String?
        if let item = selected(in: results)?.pick.payload, case .sessionPath = item.ref,
           let machine = machines.first(where: { $0.environment.name == item.machine ?? store?.environmentName }) {
            start = machine.startRefusal ?? "↩ starts a Session on \(machine.environment.name)."
        }
        let notes = [missing, start == missing ? nil : start].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    func pickMachine(_ index: Int) {
        guard !isPlacing, case let buttons = machineButtons, buttons.indices.contains(index) else { return }
        target.pick(index, in: buttons)
        selectedID = nil
        placingFailure = nil
    }

    /// ⌥1–⌥9 while the machine buttons show. They take every one of these keys: one with no button would else reach the
    /// App Window behind the palette.
    func handleMachineKey(_ trigger: KeyTrigger) -> Bool {
        guard let index = Self.machineDigits.firstIndex(of: trigger), !machineButtons.isEmpty else { return false }
        pickMachine(index)
        return true
    }

    private static let machineDigits = (1...9).map { KeyTrigger(modifiers: .option, key: .character(Character("\($0)"))) }
}
