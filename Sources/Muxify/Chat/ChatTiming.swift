import Foundation
import MuxifyCore

enum ChatTiming {
    static func clockOffset(hostNow: Date?, receivedAt: Date) -> TimeInterval {
        hostNow?.timeIntervalSince(receivedAt) ?? 0
    }

    static func statusSince(_ status: AgentStatus, entries: [ConversationEntry], markers: [Marker], turns: [Int: TurnSpan]) -> Date? {
        switch status {
        case .working:
            if let current = turns.values.max(by: { $0.turn < $1.turn }), current.ended == nil {
                return current.started
            }
            return entries.last { $0.entry.role == .user && $0.entry.meta == nil }?.entry.at
        case .done, .failed, .blocked:
            let entryAt = entries.lazy.reversed().compactMap(\.entry.at).first
            let markerAt = markers.lazy.reversed().compactMap(\.at).first
            return [entryAt, markerAt].compactMap { $0 }.max()
        }
    }

    static func since(_ time: Date?, now: Date, clockOffset: TimeInterval = 0, fallback: Date? = nil) -> String {
        let elapsed = if let time { now.timeIntervalSince(time) + clockOffset } else { now.timeIntervalSince(fallback ?? now) }
        let minutes = Int(max(0, elapsed) / 60)
        switch minutes {
        case 0: return "just now"
        case ..<60: return "\(minutes) min ago"
        case ..<1440: return "\(minutes / 60) h ago"
        default: return "\(minutes / 1440) d ago"
        }
    }

    static func turnLine(_ turn: TurnSpan, timeZone: TimeZone = .current) -> String? {
        guard let ended = turn.ended else { return nil }
        let seconds = max(0, turn.durationMs.map { $0 / 1000 } ?? Int(ended.timeIntervalSince(turn.started)))
        let duration = switch seconds {
        case ..<60: "\(seconds) s"
        case ..<3600: "\(seconds / 60) min"
        default: "\(seconds / 3600) h \(seconds / 60 % 60) min"
        }
        let words = switch turn.end ?? .done {
        case .done: "Worked"
        case .failed: "Failed after"
        case .aborted: "Stopped after"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute], from: ended)
        return "\(words) \(duration) · \(String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0))"
    }
}
