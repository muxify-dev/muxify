import Foundation

/// What a Codex Transcript says that no hook reports: that the turn ended, and that a review ended. Codex runs no hook
/// at the end of a turn whose command removed the conversation's folder, so its report would say `working` or `blocked`
/// for ever.
enum CodexTurns {
    struct TurnEnd: Equatable {
        var at: Date
        /// `task_complete` or `turn_aborted`.
        var event: String
    }

    /// The newest end of a turn and of a review in a Transcript.
    struct Ends: Equatable {
        /// Nil also when a later turn started.
        var turn: TurnEnd?
        var review: Date?
    }

    /// Codex writes little after the end of a turn, so the last bytes hold it.
    static let tailBytes: UInt64 = 256 * 1024
    private static let events = ["task_started", "task_complete", "turn_aborted", "raw_response_completed"].map { Data("\"\($0)\"".utf8) }

    static func ends(of transcript: String) -> Ends {
        guard let file = FileHandle(forReadingAtPath: transcript) else { return Ends() }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd(), (try? file.seek(toOffset: size - min(size, tailBytes))) != nil,
              let tail = try? file.readToEnd() else { return Ends() }
        var ends = Ends()
        // The first line can be cut, and then it is no JSON. Most records are none of the events, and long.
        for line in tail.split(separator: UInt8(ascii: "\n")) where events.contains(where: { line.range(of: $0) != nil }) {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any], record["type"] as? String == "event_msg",
                  let payload = record["payload"] as? [String: Any], let type = payload["type"] as? String,
                  let at = TranscriptFormat.date(record["timestamp"]) else { continue }
            switch type {
            case "task_started": ends.turn = nil
            case "task_complete", "turn_aborted": ends.turn = TurnEnd(at: at, event: type)
            case "raw_response_completed" where payload["guardian"] is [String: Any]: ends.review = at
            default: continue
            }
        }
        return ends
    }

    /// Gives each Codex Pane what its Transcript says since its report. Only this machine's Transcripts can be read.
    static func apply(to snapshot: inout TmuxSnapshot, ends: (String) -> Ends = ends(of:)) {
        for index in snapshot.panes.indices {
            // Each hook event changes the time, which alone is no change of the Pane to send.
            defer { snapshot.panes[index].agentReported = nil }
            guard let transcript = watched(snapshot.panes[index]), let reported = snapshot.panes[index].agentReported else { continue }
            let ends = ends(transcript)
            if let turn = ends.turn, turn.at > reported {
                snapshot.panes[index].agentStatus = AgentStatus.done.rawValue
                snapshot.panes[index].agentEvent = turn.event
                snapshot.panes[index].agentReviews = false
            } else if let review = ends.review, review > reported {
                snapshot.panes[index].agentReviews = false
            }
        }
    }

    /// The Transcripts whose ends can change what `apply` gives.
    static func watched(in snapshot: TmuxSnapshot) -> [String] {
        Array(Set(snapshot.panes.compactMap(watched))).sorted()
    }

    private static func watched(_ pane: TmuxPane) -> String? {
        guard pane.command == "codex", !pane.agentTranscript.isEmpty,
              [AgentStatus.working.rawValue, AgentStatus.blocked.rawValue].contains(pane.agentStatus) else { return nil }
        return pane.agentTranscript
    }
}
