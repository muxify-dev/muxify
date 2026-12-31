import AppKit
import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

final class PaneRecorderTests: XCTestCase {
    override func tearDown() {
        PaneRecorder.setOn(false)
        PaneRecorder.setCounts(false)
    }

    func testItCountsWithNoRecordingAndKeepsTheNumbersOfASurfaceThatClosed() {
        PaneRecorder.setOn(false)
        let time = Time()
        let name = PaneRecorder.Name(environment: "A Host", pane: "%7")
        let idle = PaneRecorder(name: PaneRecorder.Name(environment: "A Host", pane: "%8"))
        var recorder = PaneRecorder(name: name, now: { time.value })
        recorder.record(.key)
        XCTAssertEqual(PaneRecorder.takeMinute(), [], "it counts only while Diagnostics is on")

        PaneRecorder.setCounts(true)
        recorder.record(.key)
        time.value = 0.25
        recorder.record(.tmux(Data("secret".utf8)))
        // A Window switch makes a new Surface for the same Pane.
        recorder = PaneRecorder(name: name, now: { time.value })
        recorder.record(.read([Data("secret".utf8)]))
        recorder.record(.paused)
        time.value = 0.75
        recorder.ghosttyRead(since: 0.25)
        XCTAssertEqual(PaneRecorder.takeMinute().map(\.text), [
            "pane environment=A_Host pane=%7 bytes=6 outputs=1 reads=1 pauses=1 wait_ms.max=500.0 echoes=1 echo_ms.p50=250.0 echo_ms.max=250.0",
        ])
        XCTAssertEqual(PaneRecorder.takeMinute(), [], "each minute starts from zero")
        XCTAssertEqual(recorder.entries, [], "to count keeps nothing of the Pane")
        withExtendedLifetime(idle) {}
    }

    func testItRecordsOnlyWhileItIsOnAndForgetsAllWhenItGoesOff() {
        PaneRecorder.setOn(false)
        let recorder = PaneRecorder()
        recorder.record(.key)
        XCTAssertEqual(recorder.entries, [])
        PaneRecorder.setOn(true)
        recorder.record(.tmux(Data("secret".utf8)))
        XCTAssertEqual(recorder.entries.map(\.event), [.tmux(Data("secret".utf8))])
        PaneRecorder.setOn(false)
        PaneRecorder.setOn(true)
        XCTAssertEqual(recorder.entries, [])
    }

    func testItKeepsTheNewestBytesWithinItsLimit() {
        PaneRecorder.setOn(true)
        let recorder = PaneRecorder(byteLimit: 10_000)
        for number in 0..<1000 { recorder.record(.ghostty(Data(repeating: UInt8(number % 256), count: 100))) }
        let entries = recorder.entries
        XCTAssertLessThanOrEqual(entries.reduce(0) { $0 + $1.event.size }, 10_000)
        XCTAssertGreaterThan(entries.count, 40)
        XCTAssertEqual(entries.last?.event, .ghostty(Data(repeating: UInt8(999 % 256), count: 100)))

        recorder.record(.ghostty(Data(count: 20_000)))
        XCTAssertEqual(recorder.entries.map(\.event.size), [20_000], "the newest entry stays, however large")
    }

    func testItForgetsWhatIsTooOld() {
        PaneRecorder.setOn(true)
        let time = Time()
        let recorder = PaneRecorder(now: { time.value })
        recorder.record(.paused)
        time.value = PaneRecorder.age * 2
        recorder.record(.key)
        XCTAssertEqual(recorder.entries.map(\.event), [.key])
    }

    private final class Time: @unchecked Sendable {
        var value: TimeInterval = 0
    }

    func testOnlyTheUserCanReadASavedRecordingAndItGoesAfterAWeek() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var files = PaneRecordingFiles(folder: folder)
        let recording = PaneRecording(
            pane: "%7", entries: [.init(time: 10, event: .tmux(Data("a".utf8))), .init(time: 10.5, event: .key)],
            tmux: .failure(PaneRecordingError(reason: "no server")), ghostty: "a", columns: 80, rows: 24, picture: nil)
        let saved = try files.save(recording, app: "Muxify 1 (test)")

        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(saved), 0o700)
        let names = try FileManager.default.contentsOfDirectory(atPath: saved.path).sorted()
        XCTAssertEqual(names, ["ghostty.txt", "info.json", "recording.jsonl"])
        for name in names { XCTAssertEqual(try mode(saved.appendingPathComponent(name)), 0o600, name) }
        XCTAssertEqual(try String(contentsOf: saved.appendingPathComponent("recording.jsonl"), encoding: .utf8),
                       "{\"ms\":0.000,\"kind\":\"tmux\",\"bytes\":\"YQ==\"}\n{\"ms\":500.000,\"kind\":\"key\"}\n")
        let info = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: saved.appendingPathComponent("info.json"))) as? [String: Any])
        XCTAssertEqual(info["tmux_error"] as? String, "no server")
        XCTAssertNil(info["same_text"])

        let other = folder.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        files.now = { Date().addingTimeInterval(PaneRecordingFiles.kept - 60) }
        files.prune()
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        files.now = { Date().addingTimeInterval(PaneRecordingFiles.kept + 60) }
        files.prune()
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "it deletes only recordings")
    }
}

/// Records real Panes: a throwaway tmux server, its control client and Ghostty Surfaces.
@MainActor
final class PaneRecordingTests: NativePanesTestCase {
    private var directory: URL!
    private var server: TmuxServer!

    override func setUp() async throws {
        try await super.setUp()
        _ = try requireTmux()
        directory = URL(fileURLWithPath: "/tmp/mxpr-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = TmuxServer(socketPath: directory.appendingPathComponent("s").path, configPath: "/dev/null")
        PaneRecorder.setOn(true)
    }

    override func tearDown() async throws {
        PaneRecorder.setOn(false)
        try await super.tearDown()
        if let server, let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == server.socketPath {
            _ = try? server.run(["kill-server"])
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private static let program = """
        printf 'plain   \\n\\ta tab\\n漢字 ünï\\n\\033[41mred  \\033[0m\\n'; \
        i=0; while [ $i -lt 60 ]; do i=$((i+1)); printf 'wrapped-%s ' $i; done; echo; exec cat
        """

    /// Shows a Window that runs `program`, and waits until its Surface has `text`.
    private func start(_ program: String, until text: String) async throws -> TerminalSurfaceView {
        let window = try server.run(["new-session", "-d", "-x", "80", "-y", "24", "-P", "-F", "#{window_id}", program])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try show(TmuxPaneSource(invocation: server.invocation), window: XCTUnwrap(WindowID(rawValue: window)))
        await eventually("the Pane does not show \(text)") { self.surfaces.first.map { self.screen($0).contains(text) } ?? false }
        return try XCTUnwrap(surfaces.first)
    }

    private func recording() async throws -> PaneRecording {
        var answer: PaneRecording?
        panes.recording { answer = $0 }
        await eventually("no recording") { answer != nil }
        return try XCTUnwrap(answer)
    }

    /// Whether the picture has the red cells of `program`, which are near its top.
    private func hasRed(_ picture: Data?) -> Bool {
        guard let image = picture.flatMap({ NSBitmapImageRep(data: $0)?.cgImage }), let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return false }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                      bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        // The first half of the bytes is the top of the picture.
        var red = 0
        for start in stride(from: 0, to: pixels.count / 2, by: 4)
        where pixels[start] > 150 && pixels[start + 1] < 130 && pixels[start + 2] < 130 { red += 1 }
        return red > 200
    }

    func testARecordingHasBothSidesAndShowsTheSameWhenItIsPlayedAgain() async throws {
        let surface = try await start(Self.program, until: "wrapped-60")
        try server.run(["send-keys", "typed later", "Enter"])
        await eventually("no later output") { self.screen(surface).contains("typed later\ntyped later") }
        press(surface, keyCode: 7, characters: "x")
        await eventually("tmux did not echo the key") { self.screen(surface).contains("typed later\nx") }

        // Ghostty draws no text while its window is hidden, as the test's is.
        surface.setVisible(true)
        var saved: PaneRecording?
        await eventually("the picture does not show the red cells") {
            self.panes.recording { saved = $0 }
            return self.hasRed(saved?.picture)
        }
        let recording = try XCTUnwrap(saved)
        XCTAssertEqual(recording.sameText, true, "tmux:\n\(recording.tmux)\nGhostty:\n\(recording.ghostty)")
        XCTAssertTrue(recording.hasScreen)
        let events = recording.entries.map(\.event)
        XCTAssertTrue(events.contains(.key))
        XCTAssertTrue(events.contains { if case .read(let replies) = $0 { replies.count == 6 } else { false } })
        XCTAssertTrue(events.contains { if case .tmux(let bytes) = $0 { String(decoding: bytes, as: UTF8.self).contains("typed") } else { false } })

        let again = try XCTUnwrap(TerminalSurfaceView(io: .app { _ in }, delegate: delegate))
        defer { again.close() }
        again.setFrameSize(surface.frame.size)
        XCTAssertEqual(again.grid?.columns, recording.columns)
        for (index, bytes) in events.drop(while: { !$0.isScreen }).compactMap({ if case .ghostty(let bytes) = $0 { bytes } else { nil } }).enumerated() {
            if index == 0 { again.write(screen: bytes) } else { again.write(bytes) }
        }
        var text: String?
        again.readScreen { text = $0 }
        await eventually("the played recording did not end") { text != nil }
        XCTAssertEqual(text, recording.ghostty)
    }

    func testARealPaneHasItsNumbers() async throws {
        PaneRecorder.setOn(false)
        PaneRecorder.setCounts(true)
        defer { PaneRecorder.setCounts(false) }
        let surface = try await start("echo ready; exec cat", until: "ready")
        press(surface, keyCode: 7, characters: "x")
        await eventually("tmux did not echo the key") { self.screen(surface).contains("ready\nx") }
        let records = PaneRecorder.takeMinute()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(record["environment"], "Local")
        XCTAssertEqual(record["pane"], "%0")
        XCTAssertGreaterThanOrEqual(record["reads"].flatMap(Int.init) ?? 0, 1)
        XCTAssertGreaterThanOrEqual(record["bytes"].flatMap(Int.init) ?? 0, 1)
        XCTAssertGreaterThan(record["wait_ms.max"].flatMap(Double.init) ?? 0, 0)
        XCTAssertEqual(record["echoes"], "1")
    }

    func testTextThatTmuxDoesNotHaveIsSeenAndIsInTheBytesForGhostty() async throws {
        let surface = try await start("echo ready; exec cat", until: "ready")
        surface.write(Data("34G)".utf8))
        let recording = try await recording()
        XCTAssertEqual(recording.sameText, false)
        XCTAssertTrue(recording.ghostty.contains("34G)"))
        func text(_ pick: (PaneRecorder.Event) -> Data?) -> String {
            String(decoding: recording.entries.compactMap { pick($0.event) }.joined(), as: UTF8.self)
        }
        XCTAssertTrue(text { if case .ghostty(let bytes) = $0 { bytes } else { nil } }.contains("34G)"))
        XCTAssertFalse(text { if case .tmux(let bytes) = $0 { bytes } else { nil } }.contains("34G)"))
    }
}
