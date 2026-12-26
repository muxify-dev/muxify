import Foundation
import PaneCore

/// What one Batch types into a Pane.
public enum PaneInput: Equatable, Sendable {
    /// Keys by name. A prefix and its key are one input, so a break cannot part them.
    case keys([TmuxKey])
    case text(String)
    /// The bytes that a Surface made for the mouse. They are of the moment they were made in.
    case mouse(Data)
}

/// One input on its way into a Pane, with the number that the Pane keeps when tmux typed it.
public struct KeyBatch: Equatable, Sendable {
    public let number: Int
    public let pane: PaneID
    public let input: PaneInput
    public let typedAt: Date
    /// tmux runs the key's binding again without its prefix. A new connection has forgotten that.
    public let repeatsBinding: Bool
    /// The number of the unconfirmed Batch before this one, or 0. tmux types this one only behind that one, so a
    /// Batch that tmux skipped is never passed by the next.
    public fileprivate(set) var after = 0
}

/// What tmux says about a Pane at one moment.
public struct PaneMark: Equatable, Sendable {
    /// The highest number that the Pane took from this Outbox, or 0.
    public let number: Int
    /// Changes when the tmux server starts again.
    public let serverPID: Int
    /// Changes when the Pane's process is another one, also after `respawn-pane`.
    public let panePID: Int
    public let program: String

    public init(number: Int, serverPID: Int, panePID: Int, program: String) {
        self.number = number
        self.serverPID = serverPID
        self.panePID = panePID
        self.program = program
    }

    /// From a line of `KeyOutbox.markLine`. Nil for a Pane that is gone, which has no process.
    public init?(_ line: some StringProtocol) {
        let fields = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, let server = Int(fields[1]), let pane = Int(fields[2]) else { return nil }
        self.init(number: Int(fields[0]) ?? 0, serverPID: server, panePID: pane, program: String(fields[3]))
    }

    /// From the lines of `KeyOutbox.marksLine`.
    public static func panes(_ lines: [some StringProtocol]) -> [PaneID: PaneMark] {
        var marks: [PaneID: PaneMark] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), let pane = PaneID(rawValue: String(line[..<colon])),
                  let mark = PaneMark(line[line.index(after: colon)...]) else { continue }
            marks[pane] = mark
        }
        return marks
    }
}

/// The keys that tmux has not confirmed, by Pane, each with its number. It lives longer than one connection, so a key
/// typed while the link breaks is here until tmux confirms it or the human has decided about it.
public struct KeyOutbox: Sendable {
    /// Why the Batches of a Pane wait for the human.
    public enum HoldReason: Equatable, Sendable {
        /// tmux answered and did not type it, such as when another Pane was active.
        case notTyped
        /// Enter, a control key, or a key that tmux reads as a command.
        case riskyKeys
        case tooOld
        case programChanged
        /// tmux never said what the Pane was before the break.
        case unwitnessed
        /// The Pane's number went back, so nothing says whether the oldest Batch arrived.
        case numberWentBack
    }

    public enum DiscardReason: Equatable, Sendable {
        case paneGone, serverRestarted, paneReplaced
    }

    public struct Discarded: Equatable, Sendable {
        public let batch: KeyBatch
        public let reason: DiscardReason
    }

    /// A number to put on a Pane with nothing typed, so that a late line of a dead connection types nothing.
    public struct Burn: Equatable, Sendable {
        public let pane: PaneID
        public let number: Int
    }

    /// What a new connection does, in this order: the burns, then the Batches to send.
    public struct AfterBreak: Equatable, Sendable {
        public var burns: [Burn] = []
        public var send: [KeyBatch] = []
        public var held: [KeyBatch] = []
        public var discarded: [Discarded] = []
    }

    private struct Lane: Sendable {
        /// Sent, or typed with no connection, and not confirmed. In order.
        var unconfirmed: [KeyBatch] = []
        /// They wait for the human, behind all of `unconfirmed`.
        var held: [KeyBatch] = []
        var reason: HoldReason?
        var witness: PaneMark?
        /// The number of a burn that no mark has shown yet.
        var owed = 0
    }

    /// How old a Batch can be and still go again without a question.
    static let freshness: TimeInterval = 30
    /// The most bytes of text in one Batch. tmux cannot parse a line of 16000 bytes, and quoting makes a line longer.
    static let textBytes = 2048

    /// The Pane option that holds the number. Its own name, so no other app and no other run counts in it.
    public let option: String
    private var lanes: [PaneID: Lane] = [:]
    private var number = 0
    private var linkIsDown = false

    /// `token` names this Outbox: letters and digits, new for each run of the app.
    public init(token: String) {
        option = "@muxify-mac-in-\(token)"
    }

    /// Takes `input` and returns what to send now: nothing while the link is down or while the Pane's Batches wait
    /// for the human. A long text is more than one Batch. Mouse bytes that cannot go now are dropped.
    public mutating func put(_ input: PaneInput, for pane: PaneID, at now: Date, repeatsBinding: Bool = false) -> [KeyBatch] {
        var lane = lanes[pane] ?? Lane()
        var sent: [KeyBatch] = []
        for piece in Self.pieces(input) {
            let waits = !lane.held.isEmpty
            if case .mouse = piece, waits || linkIsDown { continue }
            number += 1
            var batch = KeyBatch(number: number, pane: pane, input: piece, typedAt: now, repeatsBinding: repeatsBinding)
            if waits {
                lane.held.append(batch)
            } else {
                batch.after = lane.unconfirmed.last?.number ?? 0
                lane.unconfirmed.append(batch)
                if !linkIsDown { sent.append(batch) }
            }
        }
        lanes[pane] = lane
        return sent
    }

    /// Takes `input` that was for a tmux screen that is gone, to wait for the human.
    public mutating func hold(_ input: PaneInput, for pane: PaneID, at now: Date) {
        var lane = lanes[pane] ?? Lane()
        for piece in Self.pieces(input) {
            number += 1
            lane.held.append(KeyBatch(number: number, pane: pane, input: piece, typedAt: now, repeatsBinding: false))
        }
        if lane.reason == nil || lane.held.count == 1 { lane.reason = .notTyped }
        lanes[pane] = lane
    }

    /// The marks of a connection that is up, also the one that a burn answered with: what `afterBreak` compares the
    /// next ones with.
    public mutating func saw(_ marks: [PaneID: PaneMark]) {
        guard !linkIsDown else { return }
        for (pane, mark) in marks {
            var lane = lanes[pane] ?? Lane()
            lane.witness = mark
            if mark.number >= lane.owed { lane.owed = 0 }
            lanes[pane] = lane
        }
    }

    /// Takes the mark that the line of Batch `number` answered with, or nil when the Pane is gone, and returns what
    /// was thrown away. A mark below the number means that tmux did not type the Batch.
    @discardableResult
    public mutating func answered(_ number: Int, on pane: PaneID, mark: PaneMark?) -> [Discarded] {
        guard !linkIsDown, var lane = lanes[pane], lane.unconfirmed.contains(where: { $0.number == number }) else { return [] }
        guard let mark else {
            lanes[pane] = nil
            return Self.discarded(lane, .paneGone)
        }
        lane.witness = mark
        if mark.number >= number {
            lane.unconfirmed.removeAll { $0.number <= number }
        } else {
            let skipped = lane.unconfirmed.filter { $0.number >= number && !$0.isMouse }
            lane.unconfirmed.removeAll { $0.number >= number }
            if !skipped.isEmpty {
                lane.held.insert(contentsOf: skipped, at: 0)
                lane.reason = .notTyped
            }
        }
        lanes[pane] = lane
        return []
    }

    /// The connection ended. Nothing is sent until `afterBreak`.
    public mutating func linkLost() {
        linkIsDown = true
    }

    /// Judges every Pane on a new connection. `marks` are of all Panes of the server, so a Pane with none is gone.
    /// `table` is nil where keys go to the program only.
    public mutating func afterBreak(_ marks: [PaneID: PaneMark], table: KeyTable?, at now: Date) -> AfterBreak {
        linkIsDown = false
        var result = AfterBreak()
        for pane in lanes.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard var lane = lanes[pane] else { continue }
            guard let mark = marks[pane] else {
                result.discarded += Self.discarded(lane, .paneGone)
                lanes[pane] = nil
                continue
            }
            // Before the identity of the Pane: the option outlives `respawn-pane`, so a Pane started again still
            // shows that a Batch arrived before it.
            lane.unconfirmed.removeAll { $0.number <= mark.number }
            lane.held.removeAll { $0.number <= mark.number }
            if mark.number >= lane.owed { lane.owed = 0 }
            let replaced: DiscardReason? = lane.witness.flatMap {
                $0.serverPID != mark.serverPID ? .serverRestarted : $0.panePID != mark.panePID ? .paneReplaced : nil
            }
            if let replaced {
                let dropped = Self.discarded(lane, replaced)
                result.discarded += dropped
                lane.owed = replaced == .paneReplaced ? max(lane.owed, dropped.last?.batch.number ?? 0) : 0
                (lane.unconfirmed, lane.held) = ([], [])
            } else {
                judge(&lane, mark: mark, table: table, at: now)
            }
            lane.witness = mark
            if lane.owed > 0 { result.burns.append(Burn(pane: pane, number: lane.owed)) }
            result.send += lane.unconfirmed
            result.held += lane.held
            lanes[pane] = lane
        }
        result.send.sort { $0.number < $1.number }
        return result
    }

    /// Splits the unconfirmed Batches of a Pane that is still itself into those that go again and those that wait.
    /// The first that must wait holds every one behind it.
    private func judge(_ lane: inout Lane, mark: PaneMark, table: KeyTable?, at now: Date) {
        let pending = lane.unconfirmed.filter { !$0.isMouse }
        var waits = pending.endIndex
        var reason: HoldReason?
        if let witness = lane.witness, mark.number >= witness.number, mark.program == witness.program {
            for (index, batch) in pending.enumerated() {
                guard let doubt = Self.doubt(batch, table: table, at: now) else { continue }
                (waits, reason) = (index, doubt)
                break
            }
        } else {
            waits = pending.startIndex
            reason = lane.witness.map { mark.number < $0.number ? .numberWentBack : .programChanged } ?? .unwitnessed
        }
        if waits < pending.endIndex {
            lane.held.insert(contentsOf: pending[waits...], at: 0)
            lane.reason = reason
        }
        lane.unconfirmed = Array(pending[..<waits])
        for index in lane.unconfirmed.indices {
            lane.unconfirmed[index].after = index == 0 ? 0 : lane.unconfirmed[index - 1].number
        }
    }

    public func held(on pane: PaneID) -> (reason: HoldReason, batches: [KeyBatch])? {
        guard let lane = lanes[pane], !lane.held.isEmpty, let reason = lane.reason else { return nil }
        return (reason, lane.held)
    }

    /// The human said to send the held Batches.
    public mutating func release(_ pane: PaneID) -> [KeyBatch] {
        guard !linkIsDown, var lane = lanes[pane], !lane.held.isEmpty else { return [] }
        var released = lane.held
        for index in released.indices {
            released[index].after = index == 0 ? lane.unconfirmed.last?.number ?? 0 : released[index - 1].number
        }
        lane.unconfirmed += released
        lane.held = []
        lanes[pane] = lane
        return released
    }

    /// The human threw the held Batches away, and with them those not confirmed yet: a burn covers every number below
    /// its own. Send the burn now if the link is up; `afterBreak` asks for it again until a mark shows it.
    public mutating func drop(_ pane: PaneID) -> Burn? {
        guard var lane = lanes[pane], let last = lane.held.last?.number else { return nil }
        lane.owed = last
        (lane.unconfirmed, lane.held) = ([], [])
        lanes[pane] = lane
        return Burn(pane: pane, number: last)
    }

    // MARK: - tmux command lines

    private static let markFields = "#{pid}:#{pane_pid}:#{pane_current_command}"

    /// Prints the `PaneMark` of one Pane. For a Pane that is gone its fields are empty.
    public func markLine(_ pane: PaneID) -> String {
        "display-message -p -t \(pane.rawValue) '#{\(option)}:\(Self.markFields)'"
    }

    /// Prints a line for `PaneMark.panes` for each Pane of the server.
    public var marksLine: String {
        "list-panes -a -F '#{pane_id}:#{\(option)}:\(Self.markFields)'"
    }

    /// The line that types one Batch, for the control client that shows the Pane. Its last reply is the Pane's mark.
    /// tmux types only when the mark is under the Batch's number. A failed `send-keys` stops the line before the number.
    ///
    /// With `runsBinding`, tmux looks the keys up in its key tables, and types only while the Pane is the active one:
    /// `-K` types into the active Pane. Before tmux 3.8 such a key arrives after keys that were sent later by name, and
    /// tmux 3.4 gives the program none, so a key with no binding goes by name.
    public func line(for batch: KeyBatch, runsBinding: Bool) -> String {
        let pane = batch.pane.rawValue
        var condition = "#{&&:#{e|>=:\(current),\(batch.after)},#{e|<:\(current),\(batch.number)}}"
        var target = " -t \(pane)"
        let send: String
        switch batch.input {
        case .mouse(let bytes):
            send = "send-keys -t \(pane) -H " + bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        case .keys(let keys):
            send = "send-keys \(runsBinding ? "-K" : "-t \(pane)") -- " + keys.map { Self.quote($0.name) }.joined(separator: " ")
        case .text(let text):
            send = "send-keys -t \(pane) -l -- " + Self.quote(text)
        }
        if runsBinding {
            // With no `-t`, the formats are of the client's active Pane, where `-K` types.
            condition = "#{&&:#{==:#{pane_id},\(pane)},\(condition)}"
            target = ""
        }
        return guarded(condition, target: target, "\(send) ; \(record(batch.number, on: batch.pane))") + " ; " + markLine(batch.pane)
    }

    /// The line of a `Burn`. Its last reply is the Pane's mark.
    public func line(for burn: Burn) -> String {
        guarded("#{e|<:\(current),\(burn.number)}", target: " -t \(burn.pane.rawValue)", record(burn.number, on: burn.pane))
            + " ; " + markLine(burn.pane)
    }

    /// The number on the Pane as a number: `#{<:9,10}` compares text, and no option reads as nothing.
    private var current: String { "#{e|+:0,#{\(option)}}" }

    private func record(_ number: Int, on pane: PaneID) -> String {
        "set-option -p -t \(pane.rawValue) \(option) \(number)"
    }

    private func guarded(_ condition: String, target: String, _ commands: String) -> String {
        "if-shell -F\(target) \(Self.quote(condition)) \(Self.quote(commands))"
    }

    /// `text` as one argument of a command line, which tmux reads as it is. Single quotes keep everything but cannot
    /// hold one, or a new line. Double quotes take those with escapes, and then `$` and `~` need one too.
    public static func quote(_ text: String) -> String {
        let isControl = { (scalar: Unicode.Scalar) in scalar.value < 0x20 || scalar.value == 0x7f }
        if !text.unicodeScalars.contains(where: { $0 == "'" || isControl($0) }) { return "'\(text)'" }
        var quoted = "\""
        for scalar in text.unicodeScalars {
            if isControl(scalar) {
                quoted += String(format: "\\%03o", scalar.value)
            } else {
                if "\\\"$~".unicodeScalars.contains(scalar) { quoted += "\\" }
                quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "\""
    }

    // MARK: - Rules

    /// The mouse bytes go without a word.
    private static func discarded(_ lane: Lane, _ reason: DiscardReason) -> [Discarded] {
        (lane.unconfirmed + lane.held).filter { !$0.isMouse }.map { Discarded(batch: $0, reason: reason) }
    }

    /// Empty inputs make no Batch, and a long text is cut between characters. tmux cannot hold a NUL in an argument.
    private static func pieces(_ input: PaneInput) -> [PaneInput] {
        switch input {
        case .keys(let keys): return keys.isEmpty ? [] : [input]
        case .mouse(let bytes): return bytes.isEmpty ? [] : [input]
        case .text(let text):
            var pieces: [PaneInput] = []
            var piece = String.UnicodeScalarView()
            var bytes = 0
            for scalar in text.unicodeScalars where scalar != "\0" {
                let size = String(scalar).utf8.count
                if bytes + size > textBytes {
                    pieces.append(.text(String(piece)))
                    piece = .init()
                    bytes = 0
                }
                piece.append(scalar)
                bytes += size
            }
            if bytes > 0 { pieces.append(.text(String(piece))) }
            return pieces
        }
    }

    /// Why a Batch cannot go again by itself. Only text and plain arrows that tmux gives to the program can.
    private static func doubt(_ batch: KeyBatch, table: KeyTable?, at now: Date) -> HoldReason? {
        if now.timeIntervalSince(batch.typedAt) > freshness { return .tooOld }
        if batch.repeatsBinding { return .riskyKeys }
        let keys: [TmuxKey?]
        switch batch.input {
        case .keys(let typed): keys = typed
        // Nil for a control character, such as a new line.
        case .text(let text): keys = text.unicodeScalars.map { TmuxKey(character: String($0)) }
        case .mouse: return nil
        }
        let safe = keys.allSatisfy { key in
            guard let key else { return false }
            return key.isPlain && table?.binds(key) != true
        }
        return safe ? nil : .riskyKeys
    }
}

extension KeyBatch {
    var isMouse: Bool {
        if case .mouse = input { true } else { false }
    }
}
