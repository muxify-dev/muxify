import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// How the Pane source gets a Pane its screen when a read fails or its Client stops to answer, on a throwaway tmux server.
extension TmuxPaneSourceTests {
    func testASplitWhoseReplyWasLostIsAlreadyThere() async throws {
        try await splitAcrossBreak(.output)
    }

    func testASplitThatDidNotReachTmuxRunsOnceOnTheNewClient() async throws {
        try await splitAcrossBreak(.input)
    }

    func testAnOlderTmuxGetsNoSecondSplit() async throws {
        try await splitAcrossBreak(.input, older: true)
    }

    private func splitAcrossBreak(_ side: Link.Side, older: Bool = false) async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: side)
        makeSource(scheduler: scheduler, assumedVersion: older ? "3.1" : nil, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }
        link.cut()
        var result: Result<String, Error>?
        Task {
            do { result = .success(try await source.split(.splitPane(target: id.rawValue, side: .right))) }
            catch { result = .failure(error) }
        }
        await eventually("the split never went out") { scheduler.pending > 0 }
        if side == .output {
            try await eventually("the first Client did not split") { try self.value("#{window_panes}") == "2" }
        }
        scheduler.advance(by: .seconds(60))
        await eventually("the split never finished") { result != nil }
        if older {
            XCTAssertTrue(String(describing: result).contains("older than 3.2"))
        } else {
            XCTAssertEqual(try result?.get(), "")
        }
        XCTAssertEqual(try value("#{window_panes}"), older ? "1" : "2")
    }

    func testLayoutReadRetriesAfterOneThenTwoSeconds() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .layouts)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("exec cat")
        let other = try start("exec cat")
        let second = try pane(other.rawValue)
        await attach(window)
        link.cut()
        source.show(other, columns: 80, rows: 24)
        func failures() -> Int { self.log.filter { $0.contains("of Window \(other.rawValue) failed") }.count }
        await eventually("no failed layout read") { failures() == 1 }
        scheduler.advance(by: .milliseconds(999))
        await answered()
        XCTAssertEqual(failures(), 1)
        scheduler.advance(by: .milliseconds(1))
        await answered()
        XCTAssertEqual(failures(), 2)
        try link.mend()
        scheduler.advance(by: .milliseconds(1999))
        await answered()
        XCTAssertNotEqual(lastLayout?.active, second)
        scheduler.advance(by: .milliseconds(1))
        await answered()
        XCTAssertEqual(lastLayout?.active, second)
    }

    func testAGoneWindowDropsTheInputAndDoesNotRetry() async throws {
        let scheduler = VirtualScheduler()
        makeSource(scheduler: scheduler)
        let (window, first) = try await startReader()
        let gone = try XCTUnwrap(WindowID(rawValue: "@999999"))
        await attach(window)
        source.beginSwitch(to: gone)
        source.show(gone, columns: 80, rows: 24)
        source.send(.text("secret"), to: first)
        await answered()
        XCTAssertTrue(events.contains(.layoutFailed(gone)), "\(log)")
        XCTAssertTrue(events.contains(.switchInputDropped(6)))
        await eventually("a retry or input still waits") { scheduler.pending == 0 }
        await expectTyped("", in: "first")
    }

    func testANewPickCancelsTheLayoutRetryAndIgnoresEarlierReplies() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .layouts)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("exec cat")
        let other = try start("exec cat")
        let destination = try start("exec cat")
        let last = try pane(destination.rawValue)
        await attach(window)
        link.cut()
        source.show(other, columns: 80, rows: 24)
        await answered()
        XCTAssertTrue(log.contains { $0.contains("of Window \(other.rawValue) failed") })
        try link.mend()
        events = []
        source.show(window, columns: 80, rows: 24)
        source.show(destination, columns: 80, rows: 24)
        await eventually("no final screen") { !self.screens(of: last).isEmpty }
        guard lastLayout != nil else { return }
        scheduler.advance(by: .seconds(2))
        await answered()
        XCTAssertEqual(layouts, 1)
        XCTAssertEqual(lastLayout?.active, last)
        XCTAssertFalse(events.contains(.windowChanged(other)))
    }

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
        await eventually("no failed read") {
            self.log.contains { $0.contains("of the screen of \(id.rawValue) failed") } && scheduler.pending == 2
        }

        try link.mend()
        source.show(window, columns: 90, rows: 24)
        await eventually("no screen") { !self.screens(of: id).isEmpty }
        await eventually("the earlier retry still waits") { scheduler.pending == 0 }
        scheduler.advance(by: .seconds(60))
        await answered()
        XCTAssertEqual(screens(of: id).count, 1)
    }

    func testOutputThatComesRightAfterTheScreenWasReadIsNotLost() async throws {
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .afterScreens)
        makeSource(invocation: link.invocation(server))
        let go = directory.appendingPathComponent("go").path, holds = directory.appendingPathComponent("deaf.holds").path
        let window = try start("until [ -e \(go) ]; do sleep 0.05; done; printf 'new\\n'; exec cat"), id = try pane(window.rawValue)
        link.cut()
        await attach(window)
        await eventually("the screen was not read") { FileManager.default.fileExists(atPath: holds) }

        XCTAssertTrue(FileManager.default.createFile(atPath: go, contents: nil))
        try await printed("new", in: id)
        try link.mend()
        await eventually("the output is lost") { self.text(of: id).contains("new") }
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
        XCTAssertNil(dropped(on: id))
        await eventually("the silent client stayed") { kill(client, 0) != 0 }
        XCTAssertFalse(log.contains { $0.contains("send-keys") }, "\(self.log)")
    }

    func testAKeyThatASilentClientDidNotTypeExpires() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("deaf").path, side: .input)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let (window, id) = try await startReader()
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }

        link.cut()
        source.send(.text("a"), to: id)
        scheduler.advance(by: .seconds(60))
        await eventually("no loss notice") { self.dropped(on: id) == .keys(1) }
        source.send(.text("z"), to: id)
        await expectTyped("z", in: "first")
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

    func testWakeGivesAnUnansweredClientEightSeconds() async throws {
        let scheduler = VirtualScheduler()
        let link = Link(deaf: directory.appendingPathComponent("asleep").path, side: .output)
        makeSource(scheduler: scheduler, invocation: link.invocation(server))
        let window = try start("exec cat")
        await attach(window)
        await eventually("not all read") { scheduler.pending == 0 }
        source.didWake()
        await eventually("the answer did not cancel the wake check") { scheduler.pending == 0 }
        link.cut()
        source.didWake()
        scheduler.advance(by: .seconds(7))
        XCTAssertEqual(link.tries, 1)
        scheduler.advance(by: .seconds(1))
        await eventually("no new Client") { self.layouts == 2 }
        XCTAssertEqual([linkLosses, link.tries], [1, 2])
        XCTAssertFalse(events.contains(.reconnecting(host: "Local")))
    }

    func testAClientStillConnectingAfterTenSecondsShowsOneWait() throws {
        let scheduler = VirtualScheduler()
        let window = try start("exec cat")
        makeSource(scheduler: scheduler, invocation: { _ in
            CommandInvocation(executable: "/bin/sleep", arguments: ["1000"])
        })
        source.show(window, columns: 80, rows: 24)
        scheduler.advance(by: .seconds(69))
        XCTAssertFalse(events.contains(.reconnecting(host: "Local")))
        scheduler.advance(by: .seconds(1))
        XCTAssertEqual(events.filter { $0 == .reconnecting(host: "Local") }.count, 1)
        source.tryNow()
        XCTAssertEqual(events.filter { $0 == .reconnecting(host: "Local") }.count, 1)
    }

    func testDisconnectsWithDifferentNextSteps() {
        for (detail, kind) in [("Host key verification failed.", DisconnectCause.Kind.hostKey),
                               ("Permission denied (publickey).", .authentication),
                               ("ssh: connect to host home port 22: Connection refused", .hostUnreachable),
                               ("ssh: Could not resolve hostname tmux.home", .hostUnreachable),
                               ("Muxify: tmux was not found on the remote machine.", .serverMissing),
                               ("can't find session: work", .sessionEnded),
                               ("unknown error", .unknown)] {
            XCTAssertEqual(TmuxPaneSource.cause(detail), DisconnectCause(kind, detail: detail))
        }
    }

    func testSSHRefusalBeforeTheFirstClientDoesNotAskForCredentialsAgain() async throws {
        let scheduler = VirtualScheduler()
        let window = try start("exec cat")
        source.close()
        source = TmuxPaneSource(invocation: { _ in
            XCTFail("No Client should start on a refused link")
            throw TmuxError.notReady
        }, open: {
            throw TmuxError.failed(status: 255, stderr: "Host key verification failed.")
        }, scheduler: scheduler, name: "Home")
        source.onEvent = { [unowned self] in events.append($0) }
        source.show(window, columns: 80, rows: 24)
        let cause = DisconnectCause(.hostKey, detail: "Host key verification failed.")
        await eventually("missing SSH refusal") { self.events.contains(.refused(host: "Home", cause: cause)) }
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testASynchronousFailureKeepsTheNextRetry() throws {
        let scheduler = VirtualScheduler()
        let window = try start("exec cat")
        var tries = 0
        makeSource(scheduler: scheduler, invocation: { _ in
            tries += 1
            throw TmuxError.timedOut
        })
        source.show(window, columns: 80, rows: 24)
        XCTAssertEqual(tries, 2)
        XCTAssertEqual(scheduler.pending, 1)
        scheduler.advance(by: .seconds(1))
        XCTAssertEqual(tries, 3)
        source.close()
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testRefusalStopsUntilTheUserTriesAgain() async throws {
        let scheduler = VirtualScheduler()
        let window = try start("exec cat")
        var tries = 0
        makeSource(scheduler: scheduler, invocation: { args in
            tries += 1
            if tries > 1 { return try self.server.invocation(args) }
            return CommandInvocation(executable: "/bin/sh", arguments: ["-c", "echo 'Permission denied' >&2; exit 255"])
        })
        source.show(window, columns: 80, rows: 24)
        await eventually("missing refusal") {
            self.events.contains(.refused(host: "Local", cause: DisconnectCause(.authentication, detail: "Permission denied")))
        }
        source.didWake()
        scheduler.advance(by: .seconds(120))
        XCTAssertEqual(tries, 1)
        source.tryNow()
        await eventually("the explicit try did not connect") { self.layouts == 1 }
        XCTAssertEqual(tries, 2)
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
        let silent = [60, 120, 240, 240, 240]
        let delays = [0, 1, 2, 5, 10]
        var expected = [0]
        for (limit, delay) in zip(silent, delays) {
            expected.append(try XCTUnwrap(expected.last) + limit + delay)
        }
        XCTAssertEqual(Array(starts.dropLast()), expected)
        let retry = try XCTUnwrap(starts.last) - XCTUnwrap(expected.last) - 240
        XCTAssertTrue((24...36).contains(retry))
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
