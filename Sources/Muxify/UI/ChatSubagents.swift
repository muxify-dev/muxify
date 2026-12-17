import Foundation
import MuxifyCore

/// How a sub-agent's thread row stands: what the Host says of it, and how its last Notice ended it.
struct SubagentState: Equatable {
    /// The Host's word on the sub-agent. Nil when the Host sent no `subagents` item, or its list does not have the thread.
    var subagent: Subagent?
    /// The last task notification of the thread, in the conversation that shows the row.
    var notice: Entry.Notice?

    var isRunning: Bool { subagent?.running ?? false }
}

/// The Host's list of the sub-agents of the Pane's conversation, as the Chat View draws it (ADR 0131). The Host decides
/// which of them run; the app holds no rule of its own. The Status line's count, its list and each thread row's words all
/// come from the one list, so they cannot disagree. With no list from the Host, nothing runs.
enum ChatSubagents {
    /// One row of the Status line's list: a running sub-agent, or a parent that does not run with a running one under it.
    struct Listed: Equatable {
        let subagent: Subagent
        /// 0 for a sub-agent of the Pane's Agent, 1 for one that it started, and so on.
        let depth: Int

        /// "now using Bash", or nil while the sub-agent thinks, or when it does not run.
        var nowUsing: String? { subagent.now.map { "now using \($0.tool)" } }
    }

    /// How many of each thing run, as the Status line counts them. The Host's lists decide (ADR 0131, ADR 0137).
    struct Active: Equatable {
        var subagents = 0
        var shells = 0
        var monitors = 0

        static let none = Active()
        var isEmpty: Bool { subagents == 0 && shells == 0 && monitors == 0 }
    }

    /// One row of the Status line's popover.
    enum Row: Equatable, Identifiable {
        case subagent(Listed)
        /// A background task, one level deeper than its owner's row, or at depth 0 for a task of the Pane's Agent.
        case task(BackgroundTask, depth: Int)

        var id: String {
            switch self {
            case .subagent(let listed): "subagent-\(listed.subagent.thread)"
            case .task(let task, _): "task-\(task.id)"
            }
        }

        var depth: Int {
            switch self {
            case .subagent(let listed): listed.depth
            case .task(_, let depth): depth
            }
        }

        /// "shell · make test", or nil for a sub-agent's row.
        var taskWords: String? {
            guard case .task(let task, _) = self else { return nil }
            return ChatSubagents.words(task)
        }
    }

    /// What runs, at every depth: sub-agents from `subagents`, shells and Monitors from `tasks`. None runs with no list.
    static func active(subagents: [Subagent]?, tasks: [BackgroundTask]?) -> Active {
        Active(subagents: subagents?.count { $0.running } ?? 0, shells: tasks?.count { $0.kind == .shell } ?? 0,
               monitors: tasks?.count { $0.kind == .monitor } ?? 0)
    }

    /// The running sub-agents, each one under its parent, depth first in the order of the list. A parent that does not run
    /// shows when a running one is under it, so a nested one is never out of its place.
    static func listed(_ list: [Subagent]?) -> [Listed] {
        rows(subagents: list, tasks: nil).compactMap { if case .subagent(let listed) = $0 { listed } else { nil } }
    }

    /// The rows of the popover: the Pane's own tasks first, then each running sub-agent with its tasks one level deeper, and
    /// its sub-agents after them. A sub-agent that does not run shows when a sub-agent or a task under it runs. A task whose
    /// owner is not in the list counts as the Pane's own, so each counted task has its row.
    static func rows(subagents: [Subagent]?, tasks: [BackgroundTask]?) -> [Row] {
        let list = subagents ?? []
        let known = Set(list.map(\.thread))
        var children: [String?: [Subagent]] = [:]
        for subagent in list { children[subagent.parent.flatMap { known.contains($0) ? $0 : nil }, default: []].append(subagent) }
        var owned: [String?: [BackgroundTask]] = [:]
        for task in tasks ?? [] { owned[task.owner.flatMap { known.contains($0) ? $0 : nil }, default: []].append(task) }
        func runs(_ subagent: Subagent) -> Bool {
            subagent.running || !(owned[subagent.thread] ?? []).isEmpty || (children[subagent.thread] ?? []).contains(where: runs)
        }
        func rows(under parent: String?, depth: Int) -> [Row] {
            (children[parent] ?? []).filter(runs).flatMap { subagent -> [Row] in
                [.subagent(Listed(subagent: subagent, depth: depth))] + (owned[subagent.thread] ?? []).map { .task($0, depth: depth + 1) }
                    + rows(under: subagent.thread, depth: depth + 1)
            }
        }
        return (owned[nil] ?? []).map { Row.task($0, depth: 0) } + rows(under: nil, depth: 0)
    }

    /// `rows` with each thread row's state filled in from the Host's list, for the rows to draw.
    static func settled(_ rows: [ChatRowItem], subagents: [Subagent]?) -> [ChatRowItem] {
        let byThread = Dictionary((subagents ?? []).map { ($0.thread, $0) }, uniquingKeysWith: { first, _ in first })
        var notices: [String: Entry.Notice] = [:]
        for item in rows {
            if case .notice(let entry) = item.row, let notice = entry.entry.notice, let id = notice.taskID { notices[id] = notice }
        }
        return rows.map { item in
            guard case .thread(let ref, let call, let result, _) = item.row else { return item }
            let state = SubagentState(subagent: byThread[ref.id], notice: notices[ref.id])
            return ChatRowItem(id: item.id, index: item.index, row: .thread(ref, call: call, result: result, state: state))
        }
    }

    /// "1 sub-agent · 2 shells · 1 monitor active": each part only when its count is not 0. Nil when all are 0.
    static func words(_ active: Active) -> String? {
        func part(_ count: Int, _ noun: String) -> String? { count == 0 ? nil : "\(count) \(noun)\(count == 1 ? "" : "s")" }
        let parts = [part(active.subagents, "sub-agent"), part(active.shells, "shell"), part(active.monitors, "monitor")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + " active"
    }

    /// "shell · make test" or "monitor · Watch the log": a task's row in the popover.
    static func words(_ task: BackgroundTask) -> String {
        "\(task.kind.rawValue) · \(task.title)"
    }

    /// What a thread row says after its title: the words of a Tool group for a running sub-agent, the count and time of a
    /// finished one that a notice reported.
    static func words(_ state: SubagentState) -> String? {
        if let subagent = state.subagent, subagent.running {
            guard subagent.tools > 0 || subagent.now != nil else { return "working" }
            let label = ChatToolGroups.label(done: subagent.tools, running: subagent.now.map { ($0.tool, $0.summary) })
            return label.detail.isEmpty ? label.title : label.title + " · " + label.detail
        }
        return NoticeWords.usage(state.notice)
    }
}
