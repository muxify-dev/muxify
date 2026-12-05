import Foundation

/// The numbers of the server's log lines, in the forms the phone's Log gives its own: a time as `2.3` seconds, a size
/// as `812 B`, `14.2 KB` or `2.1 MB`.
enum LogFigures {
    static func seconds(_ seconds: TimeInterval) -> String { String(format: "%.1f", max(0, seconds)) }

    static func size(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    /// `1 Topic`, `3 Topics`.
    static func count(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
}
