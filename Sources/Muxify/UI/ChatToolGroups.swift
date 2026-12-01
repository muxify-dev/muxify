import MuxifyCore

/// A run of tool rows folded into one row. The Host's Entries do not change: a group is a way to draw rows, so both passes are
/// pure functions of the rows (ADR 0111 keeps the view's state out of them).
enum ChatToolGroups {
    /// The key of the group that starts at the tool row of Entry `index`. It stays while the run grows, so a group that is
    /// open stays open.
    static func key(firstIndex index: Int) -> String { "group \(index)" }

    /// Each run of two or more tool rows that follow one another becomes one group row. Any other row ends a run, a thread row
    /// too. One tool row stays a tool row.
    static func grouped(_ rows: [ChatRowItem]) -> [ChatRowItem] {
        var out: [ChatRowItem] = []
        out.reserveCapacity(rows.count)
        var run: [ChatRowItem] = []
        func endRun() {
            if run.count >= 2, let first = run.first {
                out.append(ChatRowItem(id: "chat-group-\(first.index)", index: first.index, row: .toolGroup(key: key(firstIndex: first.index), members: run)))
            } else {
                out += run
            }
            run = []
        }
        for item in rows {
            if case .tool = item.row {
                run.append(item)
            } else {
                endRun()
                out.append(item)
            }
        }
        endRun()
        return out
    }

    /// What the list draws: a group's header row, then its members, indented, while the group's key is in `open`.
    static func flatten(_ rows: [ChatRowItem], open: Set<String>) -> [ChatRowItem] {
        rows.flatMap { item -> [ChatRowItem] in
            guard case .toolGroup(let key, let members) = item.row, open.contains(key) else { return [item] }
            return [item] + members.map { ChatRowItem(id: $0.id, index: $0.index, row: $0.row, isIndented: true) }
        }
    }

    /// The words of a group's header: how many tools ran, then the one that runs now with the summary of its call, or the
    /// names of the tools in the order they came.
    static func words(_ members: [ChatRowItem]) -> (title: String, detail: String) {
        func name(_ item: ChatRowItem) -> String {
            guard case .tool(let call, let result) = item.row else { return "tool" }
            return call?.entry.tool ?? result?.entry.tool ?? "tool"
        }
        if let last = members.last, case .tool(let call?, nil) = last.row {
            return label(done: members.count - 1, running: (name(last), ToolSummary.of(call.entry.text)))
        }
        var counts: [String: Int] = [:]
        var order: [String] = []
        for member in members {
            let tool = name(member)
            if counts[tool, default: 0] == 0 { order.append(tool) }
            counts[tool, default: 0] += 1
        }
        return ("Used \(members.count) tools", order.map { counts[$0]! > 1 ? "\($0) ×\(counts[$0]!)" : $0 }.joined(separator: " · "))
    }

    /// "Used 2 tools, now using Bash" with the summary of the call that runs, or "Used 2 tools" when none runs.
    static func label(done: Int, running: (tool: String, summary: String)?) -> (title: String, detail: String) {
        let used = "Used \(done) tool\(done == 1 ? "" : "s")"
        guard let running else { return (used, "") }
        return (used + ", now using " + running.tool, running.summary)
    }
}
