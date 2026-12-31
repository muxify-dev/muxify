import Foundation

/// A Pane's recording at the moment that the user saved it, with what tmux and Ghostty each hold of its screen.
struct PaneRecording {
    let pane: String
    let entries: [PaneRecorder.Entry]
    /// The text that tmux has, or why tmux did not give it.
    let tmux: Result<String, PaneRecordingError>
    /// The text that Ghostty has, read once it had all the output that tmux sent before its own text.
    let ghostty: String
    let columns: Int
    let rows: Int
    /// The Pane as the App Window shows it, a PNG.
    let picture: Data?

    /// Whether tmux and Ghostty have the same text. Nil when tmux gave none. Spaces at the end of a line do not count,
    /// since the two do not keep the same ones.
    var sameText: Bool? {
        guard case .success(let text) = tmux else { return nil }
        let expected = Self.lines(text), shown = Self.lines(ghostty)
        return expected.count == shown.count && zip(expected, shown).allSatisfy { line, other in
            // tmux gives a tab back as one, and Ghostty gives its cells.
            line == other || line.contains("\t") && Self.words(line) == Self.words(other)
        }
    }

    private static func words(_ line: Substring) -> [Substring] { line.split { $0 == " " || $0 == "\t" } }

    /// Whether Ghostty got a whole screen in it, which starts with a full reset. A new terminal that gets the bytes from
    /// there on shows the same.
    var hasScreen: Bool { entries.contains { $0.event.isScreen } }

    private static func lines(_ text: String) -> [Substring] {
        var lines: [Substring] = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.lastIndex { $0 != " " && $0 != "\t" }.map { line[...$0] } ?? ""
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}

struct PaneRecordingError: Error, Equatable {
    let reason: String
}

/// Writes each saved recording into a folder of its own, in `panes` of the Diagnostics log's folder, that only the user
/// can read. docs/development.md says what each file holds.
struct PaneRecordingFiles {
    static let kept: TimeInterval = 7 * 24 * 3600

    let folder: URL
    // clock: a folder is named by the real time, and deleted a week after it.
    var now: () -> Date = Date.init

    /// The folder that it wrote.
    func save(_ recording: PaneRecording, app: String) throws -> URL {
        prune()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss-SSS"
        let target = folder.appendingPathComponent("\(formatter.string(from: now()))-pane\(recording.pane.filter(\.isNumber))",
                                                   isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try write(Self.lines(of: recording.entries), to: "recording.jsonl", in: target)
            try write(Data(recording.ghostty.utf8), to: "ghostty.txt", in: target)
            if case .success(let text) = recording.tmux { try write(Data(text.utf8), to: "tmux.txt", in: target) }
            if let picture = recording.picture { try write(picture, to: "picture.png", in: target) }
            try write(info(of: recording, app: app), to: "info.json", in: target)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    /// Deletes the recordings that are over a week old.
    func prune() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let cutoff = now().addingTimeInterval(-Self.kept)
        for old in folders where old.lastPathComponent.wholeMatch(of: /\d{4}-\d{2}-\d{2}-\d{6}-\d{3}-pane\d+/) != nil {
            let modified = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, modified < cutoff { try? FileManager.default.removeItem(at: old) }
        }
    }

    private func write(_ data: Data, to name: String, in target: URL) throws {
        let file = target.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw PaneRecordingError(reason: "cannot write \(file.path)")
        }
    }

    private struct Info: Encodable {
        let pane, app, saved: String
        let columns, rows: Int
        let sameText: Bool?
        let tmuxError: String?
        let hasScreen: Bool
        let seconds: Double
    }

    private func info(of recording: PaneRecording, app: String) throws -> Data {
        var tmuxError: String?
        if case .failure(let error) = recording.tmux { tmuxError = error.reason }
        let times = recording.entries.map(\.time)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(Info(
            pane: recording.pane, app: app, saved: now().ISO8601Format(), columns: recording.columns, rows: recording.rows,
            sameText: recording.sameText, tmuxError: tmuxError, hasScreen: recording.hasScreen,
            seconds: (times.last ?? 0) - (times.first ?? 0)))
    }

    /// One JSON object a line. `ms` counts from the first entry, and bytes are in base64.
    private static func lines(of entries: [PaneRecorder.Entry]) -> Data {
        let start = entries.first?.time ?? 0
        var data = Data()
        for entry in entries {
            let fields = switch entry.event {
            case .tmux(let bytes): #""kind":"tmux","bytes":"\#(bytes.base64EncodedString())""#
            case .read(let replies):
                #""kind":"read","replies":[\#(replies.map { "\"\($0.base64EncodedString())\"" }.joined(separator: ","))]"#
            case .paused: #""kind":"paused""#
            case .ghostty(let bytes): #""kind":"ghostty","bytes":"\#(bytes.base64EncodedString())""#
            case .resized(let columns, let rows): #""kind":"resized","columns":\#(columns),"rows":\#(rows)"#
            case .key: #""kind":"key""#
            }
            data.append(contentsOf: "{\"ms\":\(String(format: "%.3f", (entry.time - start) * 1000)),\(fields)}\n".utf8)
        }
        return data
    }
}
