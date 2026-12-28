import Foundation
import MuxifyCore

@MainActor
final class HostOutbox {
    enum Target: Hashable {
        case board, conversation(String), approval(String)
    }

    private var turns: [Target: [CheckedContinuation<Void, Never>]] = [:]

    private func take(_ target: Target) async {
        if turns[target] == nil { turns[target] = []; return }
        await withCheckedContinuation { turns[target, default: []].append($0) }
    }

    private func leave(_ target: Target) {
        if turns[target]?.isEmpty == true { turns[target] = nil }
        else { turns[target]?.removeFirst().resume() }
    }

    /// Sends an edit once `connected` returns, and again after each lost channel, until the server answers. `connected`
    /// throws when the link will not connect again.
    func deliverEdit<Response>(connected: () async throws -> Void, send: () async throws -> Response,
                               lost: (Error) -> Bool) async throws -> Response {
        var lane = EditLane.State.waiting
        while true {
            try await connected()
            lane = EditLane.step(lane, .connected).state
            do { return try await send() } catch {
                lane = EditLane.step(lane, .input(lost(error) ? .channelEnded : .refused)).state
                if case .ended = lane { throw error }
            }
        }
    }

    func deliver<Response>(to target: Target, send: (WriteLane.Attempt) async throws -> Response,
                           lost: (Error) -> Bool) async throws -> Response {
        await take(target)
        defer { leave(target) }
        var say = SayLane.State.queued
        var write = WriteLane.State.sending(.first)
        var effects: [WriteLane.Effect] = [.send(.first)]
        if case .conversation = target {
            (say, effects) = SayLane.step(say, .input(.turn))
        }
        func advance(_ event: WriteLane.Event) {
            if case .conversation = target {
                (say, effects) = SayLane.step(say, .input(.write(event)))
            } else {
                (write, effects) = WriteLane.step(write, .input(event))
            }
        }
        while case .send(let attempt) = effects.first {
            try Task.checkCancellation()
            do {
                let answer = try await send(attempt)
                advance(.answered)
                return answer
            } catch {
                advance(lost(error) ? .channelEnded : .failed)
                if case .settled(.inDoubt) = effects.first { throw ProtocolError.channelEnded }
                if case .settled = effects.first { throw error }
            }
        }
        throw ProtocolError.channelEnded
    }
}
