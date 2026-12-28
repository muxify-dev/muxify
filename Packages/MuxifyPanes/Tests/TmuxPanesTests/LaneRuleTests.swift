import PaneCore
import TmuxPanes
import XCTest

final class LaneRuleTests: XCTestCase {
    let split = SplitLane.Sent(op: 7, verb: .right, session: "$1", guarded: true, serverPID: 20)

    func testEachKindDeclaresHowItRecovers() {
        XCTAssertEqual(SplitLane.afterBreak, .askFirst)
        XCTAssertEqual(WriteLane.afterBreak, .sendAgain)
        XCTAssertEqual(SayLane.afterBreak, .sendAgain)
        XCTAssertEqual(EditLane.afterBreak, .sendAgain)
    }

    func testOnlyAClosedChannelCanAskForTheSecondSend() {
        let first = WriteLane.State.sending(.first)
        XCTAssertEqual(WriteLane.step(first, .lost).effects, [])
        XCTAssertEqual(WriteLane.step(first, .connected).effects, [])
        XCTAssertEqual(WriteLane.step(first, .input(.failed)).effects, [.settled(.thrown)])
        let second = WriteLane.step(first, .input(.channelEnded))
        XCTAssertEqual(second.effects, [.send(.second)])
        XCTAssertEqual(WriteLane.step(second.state, .input(.failed)).effects, [.settled(.inDoubt(.failure))])
        XCTAssertEqual(WriteLane.step(second.state, .input(.channelEnded)).effects, [.settled(.inDoubt(.channelEnded))])
    }

    func testALateAnswerCanSettleDoubtOnce() {
        let timedOut = WriteLane.step(.sending(.first), .input(.deadline))
        XCTAssertEqual(timedOut.effects, [.settled(.inDoubt(.deadline))])
        XCTAssertEqual(WriteLane.step(timedOut.state, .input(.failed)).effects, [.settled(.thrown)])
        XCTAssertEqual(WriteLane.step(timedOut.state, .input(.channelEnded)).effects, [])
        let late = WriteLane.step(timedOut.state, .input(.answered))
        XCTAssertEqual(late.effects, [.settled(.answered)])
        XCTAssertEqual(WriteLane.step(late.state, .input(.failed)).effects, [])
    }

    func testSayWaitsForItsTurnAndUsesTheWriteRule() {
        XCTAssertEqual(SayLane.step(.queued, .connected).effects, [])
        XCTAssertEqual(SayLane.step(.queued, .input(.write(.deadline))).state, .queued)
        let first = SayLane.step(.queued, .input(.turn))
        XCTAssertEqual(first.effects, [.send(.first)])
        XCTAssertEqual(SayLane.step(first.state, .input(.turn)).effects, [])
        let retry = SayLane.step(first.state, .input(.write(.channelEnded)))
        XCTAssertEqual(retry.effects, [.send(.second)])
        XCTAssertEqual(SayLane.step(retry.state, .input(.write(.answered))).effects, [.settled(.answered)])
    }

    func testAnEditGoesAgainAfterEveryBreakUntilItsAnswer() {
        var state = EditLane.State.waiting
        for end: LaneEvent<EditLane.Event> in [.lost, .input(.channelEnded), .input(.deadline)] {
            let sent = EditLane.step(state, .connected)
            XCTAssertEqual(sent.effects, [.send])
            XCTAssertEqual(EditLane.step(sent.state, .connected).effects, [], "one send for each channel")
            state = EditLane.step(sent.state, end).state
            XCTAssertEqual(state, .waiting)
        }
        let answered = EditLane.step(.sending, .input(.answered))
        XCTAssertEqual(answered.effects, [.settled(.answered)])
        XCTAssertEqual(EditLane.step(answered.state, .connected).effects, [])
        XCTAssertEqual(EditLane.step(.sending, .input(.refused)).effects, [.settled(.refused)])
    }

    func testSplitChecksTheSameOpAfterEveryBreak() {
        let tap = SplitLane.Event.tapped(.right, session: "$1", guarded: true, serverPID: 20)
        let first = SplitLane.step(.init(nextOp: 7), .input(tap))
        XCTAssertEqual(first.effects, [.send(split)])
        XCTAssertEqual(SplitLane.step(first.state, .input(tap)).effects, [])
        let kept = SplitLane.step(first.state, .lost)
        XCTAssertEqual(kept.effects, [.settled(op: 7, outcome: .waits)])
        let check = SplitLane.step(kept.state, .connected)
        XCTAssertEqual(check.effects, [.read(split)])
        XCTAssertEqual(SplitLane.step(check.state, .lost).state, kept.state)
        let ran = SplitLane.step(check.state, read(7))
        XCTAssertEqual(ran.state, .init(nextOp: 8))
        XCTAssertEqual(ran.effects, [.settled(op: 7, outcome: .made("%4"))])
        let retry = SplitLane.step(check.state, read(6))
        XCTAssertEqual(retry.effects, [.send(split)])
        XCTAssertEqual(SplitLane.step(retry.state, read(7)).state, ran.state)
    }

    func testAnOpFromAnotherServerCannotAuthorizeAResend() {
        let state = SplitLane.State(nextOp: 8, phase: .checking(split))
        for answer in [read(0, pid: 21), read(7, pid: 21), .input(.answered(.gone)), .input(.answered(.failed("closed")))] {
            let result = SplitLane.step(state, answer)
            guard case .settled(7, .dropped) = result.effects.first else { return XCTFail("Uncertain split repeated") }
            XCTAssertEqual(result.effects.count, 1)
        }
    }

    func testOnlyAnOldServerCanUseTheActivePaneAndItCannotRetry() {
        let tap = SplitLane.Event.tapped(.newWindow, session: "$1", guarded: false, serverPID: nil)
        let old = SplitLane.step(.init(), .input(tap)).state
        XCTAssertEqual(SplitLane.step(old, read(1, made: nil)).effects, [.settled(op: 1, outcome: .made("%5"))])
        XCTAssertEqual(SplitLane.step(old, .lost).state.phase, .idle)
        let current = SplitLane.State(nextOp: 8, phase: .sending(split, again: false, doubt: false))
        XCTAssertEqual(SplitLane.step(current, read(6)).effects, [.settled(op: 7, outcome: .refused("tmux did not run it"))])
        guard case .settled(7, .dropped) = SplitLane.step(current, read(7, made: nil)).effects.first else {
            return XCTFail("A different Pane got the split")
        }
    }

    func testADeadlineSettlesTheTapOnceAndAcceptsALateAnswer() {
        let state = SplitLane.State(nextOp: 8, phase: .sending(split, again: false, doubt: false))
        XCTAssertEqual(SplitLane.step(state, .input(.deadline(op: 6))).effects, [])
        let late = SplitLane.step(state, .input(.deadline(op: 7)))
        XCTAssertEqual(late.effects, [.doubt(op: 7), .settled(op: 7, outcome: .waits)])
        XCTAssertEqual(SplitLane.step(late.state, .input(.deadline(op: 7))).effects, [])
        XCTAssertEqual(SplitLane.step(late.state, read(7)).effects, [.settled(op: 7, outcome: .made("%4"))])
    }

    private func read(_ held: Int, pid: Int = 20, made: String? = "%4") -> LaneEvent<SplitLane.Event> {
        .input(.answered(.read(held: held, serverPID: pid, error: nil, made: made, active: "%5")))
    }
}
