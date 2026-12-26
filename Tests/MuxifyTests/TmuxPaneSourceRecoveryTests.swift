import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// How the Pane source gets a Pane its screen when a read fails or its Client stops to answer, on a throwaway tmux server.
extension TmuxPaneSourceTests {
    func testAReadThatTmuxRefusesIsRepeatedAfterGrowingPausesUntilTheScreenComes() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .screens)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("printf 'here\\n'; exec cat")
        let id = try pane(window.rawValue)
        try await printed("here", in: id)
        link.cut()
        await attach(window)
        func failures() -> Int { self.log.filter { $0.contains("of the screen of \(id.rawValue) failed") }.count }
        await eventually("no failed read: \(self.log)") { failures() == 1 }
        XCTAssertEqual(screensLate, [])

        // The grace time ends when the second read starts.
        scheduler.advance(by: .milliseconds(999))
        XCTAssertEqual(screensLate, [])
        scheduler.advance(by: .milliseconds(1))
        XCTAssertEqual(screensLate.count, 1)
        await eventually("no second read: \(self.log)") { failures() == 2 }
        scheduler.advance(by: .milliseconds(1999))
        // An answer that comes after all that the source sent before it.
        await answered()
        XCTAssertEqual(failures(), 2, "\(self.log)")
        XCTAssertEqual(screens(of: id), [])

        try link.mend()
        scheduler.advance(by: .milliseconds(1))
        await eventually("no screen") { self.text(of: id).contains("here") }
        source.send(.text("typed"), to: id)
        await eventually("no output after the screen") { self.text(of: id).contains("typed") }
        await eventually("something still waits") { scheduler.pending == 0 }
        XCTAssertEqual(screens(of: id).count, 1)
        XCTAssertFalse(log.joined().contains("here") || log.joined().contains("typed"), "the log has what the Pane shows: \(self.log)")
    }

    func testANewSizeReadsAPaneWhoseReadFailedAtOnce() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .screens)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("exec cat"), id = try pane(window.rawValue)
        link.cut()
        await attach(window)
        await eventually("no failed read") { scheduler.pending == 2 }

        try link.mend()
        source.show(window, columns: 90, rows: 24)
        await eventually("no screen") { !self.screens(of: id).isEmpty }
        await eventually("the earlier retry still waits") { scheduler.pending == 0 }
        scheduler.advance(by: .seconds(60))
        await answered()
        XCTAssertEqual(screens(of: id).count, 1)
    }

    func testAClientThatDoesNotAnswerIsReplacedAndAKeyThatItTypedIsNotTypedAgain() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .output)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }
        let client = try clientPID()

        link.cut()
        source.send(.text("a"), to: id)
        await expectTyped("a", in: "first")
        scheduler.advance(by: .milliseconds(15_999))
        XCTAssertEqual(silences, [])
        scheduler.advance(by: .milliseconds(1))
        XCTAssertEqual(silences, [true])
        scheduler.advance(by: .milliseconds(43_999))
        XCTAssertEqual([linkLosses, link.tries], [0, 1])
        scheduler.advance(by: .milliseconds(1))
        XCTAssertEqual([linkLosses, link.tries], [1, 2])

        await eventually("no new client") { self.layouts == 2 && scheduler.pending == 0 }
        source.send(.text("z"), to: id)
        await expectTyped("az", in: "first")
        XCTAssertNil(held(on: id))
        await eventually("the silent client stayed") { kill(client, 0) != 0 }
        XCTAssertFalse(log.contains { $0.contains("send-keys") }, "\(self.log)")
    }

    func testAKeyThatASilentClientDidNotTypeWaitsForTheHumanAndIsTypedOnce() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }

        link.cut()
        source.send(.text("a"), to: id)
        scheduler.advance(by: .seconds(60))
        await eventually("the key is not held") { self.held(on: id) == HeldKeys(reason: .tooOld, inputs: [.text("a")]) }
        source.releaseHeld(id)
        source.send(.text("z"), to: id)
        await expectTyped("az", in: "first")
    }

    /// A binding that runs a script holds back the answers, but not the output of the Panes.
    func testOutputStartsTheTimeAgainAndALateAnswerEndsTheNotice() async throws {
        let scheduler = VirtualScheduler()
        let link = Link()
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let wait = directory.appendingPathComponent("wait").path
        XCTAssertTrue(FileManager.default.createFile(atPath: wait, contents: nil))
        defer { try? FileManager.default.removeItem(atPath: wait) }
        let window = try start("exec cat"), id = try pane(window.rawValue)
        try server.run(["bind-key", "-n", "F5", "run-shell", "while [ -e \(wait) ]; do sleep 0.05; done"])
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }

        source.send(.keys([key(.function(5))]), to: id)
        for round in 1...10 {
            scheduler.advance(by: .seconds(7))
            try server.run(["send-keys", "-t", id.rawValue, "-l", "round-\(round) "])
            await eventually("no output") { self.text(of: id).contains("round-\(round) ") }
        }
        XCTAssertEqual(silences, [])
        scheduler.advance(by: .seconds(16))
        XCTAssertEqual(silences, [true])

        try FileManager.default.removeItem(atPath: wait)
        await eventually("the answer did not end the notice") { self.silences == [true, false] }
        await eventually("something still waits") { scheduler.pending == 0 }
        scheduler.advance(by: .seconds(600))
        XCTAssertEqual([linkLosses, link.tries], [0, 1])
    }

    func testAClientThatWentSilentWithNothingToAnswerIsFoundByACheck() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .output)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("exec cat")
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }
        source.check()
        await eventually("a client that answers is still watched") { scheduler.pending == 0 }

        link.cut()
        scheduler.advance(by: .seconds(3600))
        XCTAssertEqual([linkLosses, link.tries], [0, 1])
        source.check()
        scheduler.advance(by: .seconds(16))
        XCTAssertEqual(silences, [true])
        scheduler.advance(by: .seconds(44))
        await eventually("no new client") { self.layouts == 2 }
        XCTAssertEqual([linkLosses, link.tries], [1, 2])
    }

    func testAHostThatStaysSilentGetsFewerAndFewerClients() async throws {
        let scheduler = VirtualScheduler()
        let window = try start("exec cat")
        var starts: [Int] = []
        let begin = scheduler.now
        makeSource(scheduler: scheduler, invocation: { _ in
            starts.append(Int(scheduler.now.timeIntervalSince(begin)))
            return CommandInvocation(executable: "/bin/sleep", arguments: ["1000"])
        })
        source.show(window, columns: 80, rows: 24)
        scheduler.advance(by: .seconds(1200))
        // Each waits 60, 120 and then 240 s for an answer, and the next comes after 1, 2, 4, 8, 16 s more.
        XCTAssertEqual(starts, [0, 61, 183, 427, 675, 931])
        XCTAssertEqual(silences, [true])
        XCTAssertEqual(linkLosses, 1)
    }

    /// Waits until tmux answered a question that went out after everything before it.
    private func answered() async {
        var done = false
        source.gaveAllLines(of: lastLayout!.active) { _ in done = true }
        await eventually("no answer") { done }
    }

    private var silences: [Bool] {
        events.compactMap { if case .silent(let isSilent) = $0 { isSilent } else { nil } }
    }

    private var screensLate: [PaneID] {
        events.compactMap { if case .screenLate(let pane, _) = $0 { pane } else { nil } }
    }
}
