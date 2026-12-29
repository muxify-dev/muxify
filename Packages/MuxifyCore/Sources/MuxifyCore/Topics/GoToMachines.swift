/// What a Go to… row leads to, and the machine that has it.
public struct MachineTarget: Equatable, Sendable {
    public let machine: String
    public let target: GoToTarget

    public init(machine: String, target: GoToTarget) {
        self.machine = machine
        self.target = target
    }
}

/// The rows of Go to… over several machines, as one list (ADR 0151). Each Topic and Session shows, with the name of its
/// Host. A folder name shows once: a new Session goes to one machine, so one row must say which.
public struct GoToMachines {
    public struct Part {
        public let machine: String
        /// What the machine's rows show before their details; nil for this Mac.
        public let shownName: String?
        /// Whether a Session can start there now.
        public let canStart: Bool
        public let input: GoToInput

        public init(machine: String, shownName: String?, canStart: Bool, input: GoToInput) {
            self.machine = machine
            self.shownName = shownName
            self.canStart = canStart
            self.input = input
        }
    }

    /// In the order of the Environment menu, which decides between equal rows.
    public let parts: [Part]
    /// The machine whose folders win.
    public let target: String
    /// The machine whose rows keep their plain ids. An id is unique only on its machine, so the others' ids name theirs.
    public let active: String

    public init(parts: [Part], target: String, active: String) {
        self.parts = parts
        self.target = target
        self.active = active
    }

    public func list<Payload>(_ sources: [PaletteSource], query: String, rules: PickRules, order: PaletteOrder,
                              payload: (MachineTarget) -> Payload,
                              others: (PaletteSource) -> [PickSectionInput<Payload>] = { _ in [] }) -> PickList<Payload> {
        let query = FuzzyQuery(query)
        let ranksSetAside = order == .grouped && !query.isEmpty
        let sections = sections(sources, ranksSetAside: ranksSetAside, rules: rules, payload: payload, others: others)
        return FuzzyRanker.list(sections, query: query, rules: rules, order: order)
    }

    /// The rows before any query, in the order of `sources`, then the Settled Topics, which are set aside: last with
    /// an empty query, and after an equal match for a query. With `ranksSetAside`, they join the open Topics' section.
    /// `others` gives the sections of a Source that is not built here. `rules` are those of the list that ranks them.
    public func sections<Payload>(_ sources: [PaletteSource], ranksSetAside: Bool = false, rules: PickRules,
                                  payload: (MachineTarget) -> Payload,
                                  others: (PaletteSource) -> [PickSectionInput<Payload>] = { _ in [] }) -> [PickSectionInput<Payload>] {
        func section(_ id: String, _ title: String, _ rows: [PickCandidate<MachineTarget>], currentLast: Bool) -> PickSectionInput<Payload> {
            PickSectionInput(id: id, title: title, rule: .ranked(showsWhenEmpty: true), candidates: rows, currentLast: currentLast).mapPayload(payload)
        }
        let settled = sources.contains(.topics) ? settledRows : []
        let sections = sources.flatMap { source -> [PickSectionInput<Payload>] in
            switch source {
            case .topics: [section("topics", "Topics", rows { $0.topicCandidates } + (ranksSetAside ? settled : []), currentLast: true)]
            case .sessions: [section("sessions", "Sessions", oneRowForEachFolder(rows { $0.sessionCandidates }, rules: rules), currentLast: true)]
            case .windows, .agents, .commands: others(source)
            }
        }
        return sections + (ranksSetAside || settled.isEmpty ? [] : [section("settled", "Settled", settled, currentLast: false)])
    }

    private func rows(_ candidates: (GoToInput) -> [PickCandidate<GoToTarget>]) -> [PickCandidate<MachineTarget>] {
        parts.flatMap { part in candidates(part.input).map { shown($0, of: part) } }
    }

    /// The Settled Topics of every machine, the last settled one first.
    private var settledRows: [PickCandidate<MachineTarget>] {
        let rows = parts.flatMap { part in part.input.settledCandidates.map { (at: $0.settledAt, row: shown($0.row, of: part)) } }
        return rows.enumerated().sorted { ($1.element.at, $0.offset) < ($0.element.at, $1.offset) }.map(\.element.row)
    }

    private func shown(_ row: PickCandidate<GoToTarget>, of part: Part) -> PickCandidate<MachineTarget> {
        let row = row.mapPayload { MachineTarget(machine: part.machine, target: $0) }
        guard parts.count > 1 else { return row }
        return row.on(part.shownName, idSuffix: part.machine == active ? "" : "-on-" + part.machine)
    }

    /// The machines that have the folder `name` and list no Session for it.
    public func machines(withFolder name: String, rules: PickRules) -> Set<String> {
        Set(Self.freeFolders(in: rows { $0.sessionCandidates }, rules: rules).filter { $0.name == name }.map(\.machine))
    }

    /// The folder of each row that the list would show: one whose Session it lists is not, and one whose Session the
    /// `rules` keep out of the list is.
    private static func freeFolders(in rows: [PickCandidate<MachineTarget>], rules: PickRules) -> [(name: String, machine: String)] {
        let shown = rows.filter { rules.show.contains($0.kind) }
        let listed = Set(shown.map(\.id))
        return shown.filter { $0.shadowedBy.map(listed.contains) != true }.compactMap(\.folder)
    }

    /// Leaves the folder rows of one machine for each name: the Target's, else those of the first machine that can
    /// start a Session. The Target keeps its rows also when it can start none, because no other machine takes its place.
    /// A machine that lists the folder's Session leaves the row to the next one: it would show none.
    private func oneRowForEachFolder(_ rows: [PickCandidate<MachineTarget>], rules: PickRules) -> [PickCandidate<MachineTarget>] {
        guard parts.count > 1 else { return rows }
        let starting = Set(parts.filter(\.canStart).map(\.machine))
        let places = Self.freeFolders(in: rows, rules: rules)
        var owners: [String: String] = [:]
        for place in places where place.machine == target { owners[place.name] = target }
        for place in places where starting.contains(place.machine) && owners[place.name] == nil {
            owners[place.name] = place.machine
        }
        return rows.filter { row in row.folder.map { owners[$0.name] == $0.machine } ?? true }
    }
}

private extension PickCandidate where Payload == MachineTarget {
    var folder: (name: String, machine: String)? {
        guard case .sessionPath(_, let name)? = pick.payload?.target, let machine = pick.payload?.machine else { return nil }
        return (name, machine)
    }

    /// The row as the list of several machines shows it.
    func on(_ name: String?, idSuffix: String) -> PickCandidate {
        PickCandidate(id: id + idSuffix, kind: kind, shadowedBy: shadowedBy.map { $0 + idSuffix }, symbol: symbol, title: title,
                      isDestructive: isDestructive, fields: (name.map { [.detail($0)] } ?? []) + fields, note: note, trailing: trailing, mark: mark,
                      lastVisit: lastVisit, isCurrent: isCurrent, isPinned: isPinned, unopened: unopened, activity: activity,
                      isSetAside: isSetAside, pick: pick, paste: paste)
    }
}
