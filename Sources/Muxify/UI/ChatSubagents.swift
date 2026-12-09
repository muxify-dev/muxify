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

    /// How many sub-agents run, at every depth.
    static func activeCount(_ list: [Subagent]?) -> Int {
        list?.count { $0.running } ?? 0
    }

    /// The running sub-agents, each one under its parent, depth first in the order of the list. A parent that does not run
    /// shows when a running one is under it, so a nested one is never out of its place.
    static func listed(_ list: [Subagent]?) -> [Listed] {
        guard let list else { return [] }
        let known = Set(list.map(\.thread))
        var children: [String?: [Subagent]] = [:]
        for subagent in list { children[subagent.parent.flatMap { known.contains($0) ? $0 : nil }, default: []].append(subagent) }
        func runs(_ subagent: Subagent) -> Bool {
            subagent.running || (children[subagent.thread] ?? []).contains(where: runs)
        }
        func rows(under parent: String?, depth: Int) -> [Listed] {
            (children[parent] ?? []).filter(runs).flatMap { [Listed(subagent: $0, depth: depth)] + rows(under: $0.thread, depth: depth + 1) }
        }
        return rows(under: nil, depth: 0)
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

    /// "3 sub-agents active", "1 sub-agent active", or nil with none.
    static func words(count: Int) -> String? {
        count == 0 ? nil : "\(count) sub-agent\(count == 1 ? "" : "s") active"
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
