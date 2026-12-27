import Foundation
import PaneCore

extension KeyLane {
    /// A transport that stages a paste in a tmux buffer must finish one Batch before it starts another.
    public struct Serial: Sendable {
        public enum Input: Equatable, Sendable {
            case bytes([UInt8]), gesture([UInt8])
            case key(String, modifiers: TmuxKey.Modifiers?)
            case paste(String), message(id: String, text: String), clear
        }

        public struct Batch: Equatable, Sendable {
            public let number: Int
            public let input: Input
            public let at: Int
        }

        public enum Reply: Sendable {
            case mark(PaneMark, guarded: Bool), refused, gone
        }

        public enum Event: Sendable {
            case typed(Input), connected, lost, answer(Reply), burned(Reply)
            case release(String), take(String)
            /// The command that would have made the destination Pane failed.
            case noDestination([Input])
        }

        public enum Effect: Equatable, Sendable {
            case read, deliver(Batch), burn(Int), gesturesDropped(Int)
            case dropped(DroppedInput), cleared
            case delivered(String), taken(String), discarded(String, DiscardReason)
        }

        public enum Reason: String, Sendable {
            case refused, unwitnessed, unguarded, stale
            case risky = "risky-keys"
            case changed = "program-changed"
            case unsure = "unsure-delivered"
            case noDestination = "verb-refused"
        }

        public struct Message: Equatable, Sendable {
            public let id: String
            public let text: String
            public let at: Int
            public let reason: Reason
        }

        public enum Phase: Equatable, Sendable {
            case adrift, checking(crossed: Bool), live
        }

        private struct Typed: Sendable {
            var input: Input
            let at: Int
        }

        public private(set) var phase = Phase.adrift
        public private(set) var held: [Message] = []
        public private(set) var inFlight: Batch?
        public private(set) var witness: PaneMark?
        public private(set) var owed = 0
        private var waiting: [Typed] = []

        public var pending: Int { waiting.count + held.count + (inFlight == nil ? 0 : 1) }

        public init() {}

        /// The Outbox supplies one increasing count for all Panes. Times are in milliseconds.
        public mutating func step(_ event: Event, on pane: PaneID, now: Int, next: Int,
                                  limit: Int = 2048, ttl: Int = 30_000) -> [Effect] {
            var effects: [Effect] = []
            switch event {
            case .typed(let input):
                if input.isGesture && phase != .live { return [.gesturesDropped(1)] }
                append(input, at: now)
            case .connected:
                phase = .checking(crossed: inFlight != nil || !waiting.isEmpty)
                return owed > 0 ? [.burn(owed), .read] : [.read]
            case .lost:
                phase = .adrift
                let before = pending
                if inFlight?.input.isGesture == true { inFlight = nil }
                waiting.removeAll { $0.input.isGesture }
                return before == pending ? [] : [.gesturesDropped(before - pending)]
            case .answer(let reply):
                guard phase != .adrift else { return [] }
                effects = answer(reply, on: pane, now: now, ttl: ttl)
            case .burned(let reply):
                guard phase != .adrift else { return [] }
                switch reply {
                case .gone: owed = 0
                case .mark(let mark, _) where mark.number >= owed: owed = 0
                default: break
                }
                return []
            case .release(let id):
                guard phase == .live, let index = held.firstIndex(where: { $0.id == id }) else { return [] }
                let message = held.remove(at: index)
                append(.message(id: id, text: message.text), at: now)
            case .take(let id):
                guard let index = held.firstIndex(where: { $0.id == id }) else { return [] }
                held.remove(at: index)
                return [.taken(id)]
            case .noDestination(let inputs):
                return separate(inputs.map { Typed(input: $0, at: now) }, on: pane, reason: .noDestination)
            }
            if phase == .live, inFlight == nil, !waiting.isEmpty {
                let batch = pop(next: next, limit: max(1, limit))
                inFlight = batch
                effects.append(.deliver(batch))
            }
            return effects
        }

        private mutating func append(_ input: Input, at now: Int) {
            if let last = waiting.last {
                switch (last.input, input) {
                case let (.bytes(a), .bytes(b)): waiting[waiting.count - 1].input = .bytes(a + b)
                case let (.gesture(a), .gesture(b)): waiting[waiting.count - 1].input = .gesture(a + b)
                default: waiting.append(Typed(input: input, at: now))
                }
            } else {
                waiting.append(Typed(input: input, at: now))
            }
        }

        private mutating func pop(next: Int, limit: Int) -> Batch {
            var head = waiting.removeFirst()
            if let bytes = head.input.bytes, bytes.count > limit {
                var cut = limit
                while cut > 0 && bytes[cut] & 0xc0 == 0x80 { cut -= 1 }
                if cut == 0 { cut = limit }
                let make = head.input.isGesture ? Input.gesture : Input.bytes
                waiting.insert(Typed(input: make(Array(bytes[cut...])), at: head.at), at: 0)
                head.input = make(Array(bytes[..<cut]))
            }
            return Batch(number: next, input: head.input, at: head.at)
        }

        private mutating func answer(_ reply: Reply, on pane: PaneID, now: Int, ttl: Int) -> [Effect] {
            let checking = phase
            guard checking != .live || inFlight != nil else { return [] }
            phase = .live
            let previous = witness
            switch reply {
            case .gone:
                witness = nil
                owed = 0
                return reject(on: pane, reason: .unwitnessed, discard: .paneGone)
            case .refused:
                if checking == .checking(crossed: false) { return [] }
                return reject(on: pane, reason: .refused)
            case .mark(let mark, let guarded):
                witness = mark
                if mark.number >= owed { owed = 0 }
                var effects: [Effect] = []
                if let batch = inFlight, batch.number <= mark.number {
                    inFlight = nil
                    switch batch.input {
                    case .message(let id, _): effects.append(.delivered(id))
                    case .clear: effects.append(.cleared)
                    default: break
                    }
                }
                let crossed = checking == .checking(crossed: true)
                let decision = KeyLane.recovery(previous, mark, pending: crossed ? queue : [], crossed: crossed, limit: Double(ttl),
                                                age: { Double(now) - Double($0.at) }, plain: { $0.input.plain })
                switch decision {
                case .discard(let reason):
                    return effects + reject(on: pane, reason: .changed, discard: reason)
                case .drop(var reason):
                    if !guarded, case .message = inFlight?.input { reason = .unguarded }
                    return effects + reject(on: pane, reason: reason)
                case .replay:
                    if let batch = inFlight {
                        if checking == .live { return reject(on: pane, reason: .unsure) }
                        effects.append(.deliver(batch))
                    }
                    return effects
                }
            }
        }

        private var queue: [Typed] {
            guard let batch = inFlight else { return waiting }
            return [Typed(input: batch.input, at: batch.at)] + waiting
        }

        private mutating func reject(on pane: PaneID, reason: Reason, discard: DiscardReason? = nil) -> [Effect] {
            if discard == nil, inFlight?.input.isGesture == true {
                inFlight = nil
                return [.gesturesDropped(1)]
            }
            var effects: [Effect] = []
            if let batch = inFlight, discard != .paneGone {
                owed = max(owed, batch.number)
                effects.append(.burn(owed))
            }
            let items = queue
            waiting = []
            inFlight = nil
            if let discard {
                effects += held.map { .discarded($0.id, discard) }
                held = []
            }
            return effects + separate(items, on: pane, reason: reason, discard: discard)
        }

        private mutating func separate(_ items: [Typed], on pane: PaneID, reason: Reason, discard: DiscardReason? = nil) -> [Effect] {
            var effects: [Effect] = []
            var keys = 0
            var paste = false
            for item in items {
                switch item.input {
                case .message(let id, let text):
                    if let discard { effects.append(.discarded(id, discard)) }
                    else { held.append(Message(id: id, text: text, at: item.at, reason: reason)) }
                case .paste: paste = true
                case .key, .clear: keys += 1
                case .bytes(let bytes): keys += Input.count(bytes)
                case .gesture: effects.append(.gesturesDropped(1))
                }
            }
            if keys > 0 { effects.append(.dropped(.init(pane: pane, what: .keys(keys)))) }
            if paste { effects.append(.dropped(.init(pane: pane, what: .paste))) }
            return effects
        }
    }
}

private extension KeyLane.Serial.Input {
    var isGesture: Bool {
        if case .gesture = self { return true }
        return false
    }

    var bytes: [UInt8]? {
        switch self {
        case .bytes(let bytes), .gesture(let bytes): return bytes
        default: return nil
        }
    }

    var plain: Bool {
        switch self {
        case .key(let name, let modifiers):
            let flags = modifiers ?? []
            if ["Up", "Down", "Left", "Right"].contains(name) { return flags.isEmpty }
            return TmuxKey(character: name, modifiers: flags)?.isPlain == true || (name == "Space" && flags.isEmpty)
        case .bytes(let bytes):
            guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
            return Self.normalized(text).unicodeScalars.allSatisfy { TmuxKey(character: String($0))?.isPlain == true }
        case .clear, .paste, .message, .gesture: return false
        }
    }

    static func count(_ bytes: [UInt8]) -> Int {
        normalized(String(decoding: bytes, as: UTF8.self)).count
    }

    /// The Surface can write an arrow in normal or application mode. Each is one key.
    static func normalized(_ text: String) -> String {
        guard text.contains("\u{1b}") else { return text }
        return text.replacingOccurrences(of: "\u{1b}[\\[O][ABCD]", with: "↑", options: .regularExpression)
    }
}
