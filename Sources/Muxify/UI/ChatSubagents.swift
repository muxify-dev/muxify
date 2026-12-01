import Foundation
import MuxifyCore

/// How a sub-agent's thread row stands: running or done, what it does now, and how it ended.
struct SubagentState: Equatable {
    var isRunning = false
    /// What the Host last said the running sub-agent does.
    var activity: ThreadActivity?
    /// The task notification that ended a background sub-agent.
    var notice: Entry.Notice?
}

/// Which sub-agents of a conversation still run. A thread row shows "working" only while its call has no result, but a
/// background launch gets its result at once, so the real end is the notice with the thread's id as `task_id`. The Status
/// line's count, its list and each thread row's words all come from `running`, so they cannot disagree.
enum ChatSubagents {
    /// One running sub-agent, as the Status line's list shows it.
    struct Running: Equatable {
        let ref: ThreadRef
        /// The kind of sub-agent that the call asked for, else the Agent's name.
        let name: String
        let activity: ThreadActivity?

        /// "now using Bash", or nil while the sub-agent thinks or has said nothing.
        var nowUsing: String? { activity?.now.map { "now using \($0.tool)" } }
    }

    /// The thread rows whose sub-agent runs, in the order they started.
    static func running(_ rows: [ChatRowItem], activity: [String: ThreadActivity]) -> [Running] {
        let ended = Set(rows.compactMap { item -> String? in
            if case .notice(let entry) = item.row { return entry.entry.notice?.taskID }
            return nil
        })
        return rows.compactMap { item in
            guard case .thread(let ref, let call, let result, _) = item.row,
                  SubagentRun.isRunning(result: result?.entry, ended: ended.contains(ref.id)) else { return nil }
            return Running(ref: ref, name: name(of: call.entry, kind: ref.kind), activity: activity[ref.id])
        }
    }

    /// `rows` with each thread row's state filled in, for the rows to draw.
    static func settled(_ rows: [ChatRowItem], activity: [String: ThreadActivity]) -> [ChatRowItem] {
        let running = Dictionary(running(rows, activity: activity).map { ($0.ref.id, $0) }, uniquingKeysWith: { first, _ in first })
        var notices: [String: Entry.Notice] = [:]
        for item in rows {
            if case .notice(let entry) = item.row, let notice = entry.entry.notice, let id = notice.taskID { notices[id] = notice }
        }
        return rows.map { item in
            guard case .thread(let ref, let call, let result, _) = item.row else { return item }
            let state = SubagentState(isRunning: running[ref.id] != nil, activity: running[ref.id]?.activity, notice: notices[ref.id])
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
        if state.isRunning {
            guard let activity = state.activity, activity.tools > 0 || activity.now != nil else { return "working" }
            let label = ChatToolGroups.label(done: activity.tools, running: activity.now.map { ($0.tool, $0.summary) })
            return label.detail.isEmpty ? label.title : label.title + " · " + label.detail
        }
        return NoticeWords.usage(state.notice)
    }

    private static func name(of call: Entry, kind: AgentKind) -> String {
        let input = try? JSONSerialization.jsonObject(with: Data(call.text.utf8)) as? [String: Any]
        return (input?["subagent_type"] as? String) ?? kind.displayName
    }
}
