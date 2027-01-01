import Foundation
import PaneCore

public typealias PaneInput = PaneEntry<TmuxKey>

/// One input on its way into a Pane, with the number that the Pane keeps when tmux typed it.
public struct KeyBatch: Equatable, Sendable {
    public let number: Int
    public let pane: PaneID
    public let input: PaneInput
    public let typedAt: Date
    /// A binding stays unsafe even if the new Client has a different key table.
    public let runsBinding: Bool
    /// The number of the unconfirmed Batch before this one, or 0. tmux types this one only behind that one, so a
    /// Batch that tmux skipped is never passed by the next.
    public fileprivate(set) var after = 0
}

/// What tmux says about a Pane at one moment.
public struct PaneMark: Equatable, Sendable {
    /// The highest number that the Pane took from this Lane, or 0.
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

    /// From a line of `KeyLane.markLine`. Nil for a Pane that is gone, which has no process.
    public init?(_ line: some StringProtocol) {
        let fields = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, let server = Int(fields[1]), let pane = Int(fields[2]) else { return nil }
        self.init(number: Int(fields[0]) ?? 0, serverPID: server, panePID: pane, program: String(fields[3]))
    }

    /// From the lines of `KeyLane.marksLine`.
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

/// Only a complete, safe queue can go again.
public struct KeyLane: Sendable {
    public enum DiscardReason: Equatable, Sendable {
        case paneGone, serverRestarted, paneReplaced
    }

    public struct Discarded: Equatable, Sendable {
        public let number: Int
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
        public var dropped: [DroppedInput] = []
        public var discarded: [Discarded] = []
    }

    public struct Answered: Equatable, Sendable {
        public var burns: [Burn] = []
        public var discarded: [Discarded] = []
        public var dropped: [DroppedInput] = []
    }

    fileprivate struct Lane: Sendable {
        /// Sent, or typed with no connection, and not confirmed. In order.
        var unconfirmed: [KeyBatch] = []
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

    /// `token` names this Lane: letters and digits, new for each run of the app.
    public init(token: String) {
        option = "@muxify-mac-in-\(token)"
    }

    /// Mouse reports expire as soon as the link breaks.
    public mutating func put(_ input: PaneInput, for pane: PaneID, at now: Date, runsBinding: Bool = false) -> [KeyBatch] {
        if case .mouse = input, linkIsDown { return [] }
        var lane = lanes[pane] ?? Lane()
        var sent: [KeyBatch] = []
        for piece in Self.pieces(input) {
            number += 1
            var batch = KeyBatch(number: number, pane: pane, input: piece, typedAt: now, runsBinding: runsBinding)
            batch.after = lane.unconfirmed.last?.number ?? 0
            lane.unconfirmed.append(batch)
            if !linkIsDown { sent.append(batch) }
        }
        lanes[pane] = lane
        return sent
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

    /// A mark below the requested number means that tmux skipped the Batch. No later Batch may pass it.
    @discardableResult
    public mutating func answered(_ number: Int, on pane: PaneID, mark: PaneMark?) -> Answered {
        guard !linkIsDown, var lane = lanes[pane], lane.unconfirmed.contains(where: { $0.number == number }) else { return Answered() }
        guard let mark else {
            lanes[pane] = nil
            return lane.discard(on: pane, reason: .paneGone)
        }
        lane.confirm(mark)
        lane.witness = mark
        let result = mark.number < number ? lane.discard(on: pane) : Answered()
        lanes[pane] = lane
        return result
    }

    /// Takes back the Batches of a Pane that tmux did not type, as the line of the one with this number answered `stale`.
    /// The owner types them again. Later Batches on their way name the skipped one, so tmux skips those too.
    public mutating func takeBack(_ number: Int, on pane: PaneID) -> (batches: [KeyBatch], burns: [Burn]) {
        guard !linkIsDown, var lane = lanes[pane], lane.unconfirmed.contains(where: { $0.number == number }) else { return ([], []) }
        let batches = lane.unconfirmed.filter { $0.number >= number }
        let burns = lane.discard(on: pane).burns
        lanes[pane] = lane
        return (batches, burns)
    }

    /// The owner closed the Client for good.
    public mutating func removeAll() {
        lanes.removeAll()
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
            let decision: Answered
            if let mark = marks[pane] {
                decision = lane.recover(on: pane, mark: mark, table: table, at: now)
                result.send += lane.unconfirmed
                lanes[pane] = lane
            } else {
                decision = lane.discard(on: pane, reason: .paneGone)
                lanes[pane] = nil
            }
            result.burns += decision.burns
            result.discarded += decision.discarded
            result.dropped += decision.dropped
        }
        result.send.sort { $0.number < $1.number }
        return result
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
    ///
    /// `options` is the value of `optionsFormat` that the keys were judged by. tmux tells of a new one up to a second late,
    /// so where the Session has another one by now, tmux types nothing and the line prints `stale`.
    public func line(for batch: KeyBatch, runsBinding: Bool, options: String? = nil) -> String {
        let pane = batch.pane.rawValue
        var condition = "#{&&:#{e|>=:\(current),\(batch.after)},#{e|<:\(current),\(batch.number)}}"
        var target = " -t \(pane)"
        let send: String
        switch batch.input {
        case .mouse(let bytes):
            send = "send-keys -t \(pane) -H " + bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        case .keys(let keys):
            send = "send-keys \(runsBinding ? "-K" : "-t \(pane)") -- " + keys.map { Self.quote($0.name) }.joined(separator: " ")
        case .text(let text), .paste(let text):
            send = "send-keys -t \(pane) -l -- " + Self.quote(text)
        }
        if runsBinding {
            // With no `-t`, the formats are of the client's active Pane, where `-K` types.
            condition = "#{&&:#{==:#{pane_id},\(pane)},\(condition)}"
            target = ""
        }
        var commands = "\(send) ; \(record(batch.number, on: batch.pane))"
        if let options, case .keys = batch.input {
            commands = Self.whileOptions(are: options, commands, otherwise: "display-message -p \(Self.stale)")
        }
        return guarded(condition, target: target, commands) + " ; " + markLine(batch.pane)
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

    /// The options that say what a key does before any binding is looked up.
    public static let optionsFormat = "#{prefix} #{prefix2} #{key-table}"
    /// What a line prints when the options changed before its keys came.
    public static let stale = "muxify-stale-options"

    /// Runs `commands` only while the client's Session has these options. With no `-t`, the formats are of that Session.
    public static func whileOptions(are options: String, _ commands: String, otherwise: String? = nil) -> String {
        "if-shell -F \(quote("#{==:\(optionsFormat),\(literal(options))}")) \(quote(commands))" + (otherwise.map { " " + quote($0) } ?? "")
    }

    /// `text` inside a format, where these three are syntax.
    private static func literal(_ text: String) -> String {
        text.replacing("#", with: "##").replacing(",", with: "#,").replacing("}", with: "#}")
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

    /// Empty inputs make no Batch, and a long text is cut between characters. tmux cannot hold a NUL in an argument.
    private static func pieces(_ input: PaneInput) -> [PaneInput] {
        switch input {
        case .keys(let keys): return keys.isEmpty ? [] : [input]
        case .mouse(let bytes): return bytes.isEmpty ? [] : [input]
        case .text(let text), .paste(let text):
            let make: (String) -> PaneInput
            if case .paste = input { make = PaneInput.paste } else { make = PaneInput.text }
            var pieces: [PaneInput] = []
            var piece = String.UnicodeScalarView()
            var bytes = 0
            for scalar in text.unicodeScalars where scalar != "\0" {
                let size = String(scalar).utf8.count
                if bytes + size > textBytes {
                    pieces.append(make(String(piece)))
                    piece = .init()
                    bytes = 0
                }
                piece.append(scalar)
                bytes += size
            }
            if bytes > 0 { pieces.append(make(String(piece))) }
            return pieces
        }
    }

    enum Recovery {
        case replay, drop(Serial.Reason), discard(DiscardReason)
    }

    static func recovery<Item>(_ previous: PaneMark?, _ mark: PaneMark, pending: [Item], crossed: Bool = true,
                               limit: Double, age: (Item) -> Double, plain: (Item) -> Bool) -> Recovery {
        if let previous {
            if previous.serverPID != mark.serverPID { return .discard(.serverRestarted) }
            if previous.panePID != mark.panePID { return .discard(.paneReplaced) }
        }
        guard crossed, !pending.isEmpty else { return .replay }
        guard let previous else { return .drop(.unwitnessed) }
        guard previous.number <= mark.number else { return .drop(.unsure) }
        guard previous.program == mark.program else { return .drop(.changed) }
        for item in pending {
            let elapsed = age(item)
            guard elapsed >= 0, elapsed < limit else { return .drop(.stale) }
            guard plain(item) else { return .drop(.risky) }
        }
        return .replay
    }

    fileprivate static func plain(_ batch: KeyBatch, table: KeyTable?) -> Bool {
        guard !batch.runsBinding else { return false }
        let keys: [TmuxKey?]
        switch batch.input {
        case .keys(let typed): keys = typed
        case .text(let text): keys = text.unicodeScalars.map { TmuxKey(character: String($0)) }
        case .paste, .mouse: return false
        }
        return keys.allSatisfy { key in
            guard let key else { return false }
            return key.isPlain && table?.binds(key) != true
        }
    }
}

extension KeyLane {
    public static func notices(for inputs: [PaneInput], on pane: PaneID) -> [DroppedInput] {
        var count = 0
        var paste = false
        for input in inputs {
            switch input {
            case .keys(let keys): count += keys.count
            case .text(let text): count += text.count
            case .paste: paste = true
            case .mouse: break
            }
        }
        var result: [DroppedInput] = []
        if count > 0 { result.append(DroppedInput(pane: pane, what: .keys(count))) }
        if paste { result.append(DroppedInput(pane: pane, what: .paste)) }
        return result
    }
}

private extension KeyLane.Lane {
    mutating func confirm(_ mark: PaneMark) {
        unconfirmed.removeAll { $0.number <= mark.number }
        if mark.number >= owed { owed = 0 }
    }

    mutating func discard(on pane: PaneID, reason: KeyLane.DiscardReason? = nil) -> KeyLane.Answered {
        var result = KeyLane.Answered()
        if let reason {
            result.discarded = unconfirmed.compactMap {
                if case .mouse = $0.input { return nil }
                return KeyLane.Discarded(number: $0.number, reason: reason)
            }
        }
        result.dropped = KeyLane.notices(for: unconfirmed.map(\.input), on: pane)
        if reason == .paneGone || reason == .serverRestarted {
            owed = 0
        } else {
            owed = max(owed, unconfirmed.last?.number ?? 0)
            if owed > 0 { result.burns.append(.init(pane: pane, number: owed)) }
        }
        unconfirmed = []
        return result
    }

    mutating func recover(on pane: PaneID, mark: PaneMark, table: KeyTable?, at now: Date) -> KeyLane.Answered {
        // A Pane option survives respawn. Remove confirmed Batches before checking the new process.
        confirm(mark)
        defer { witness = mark }
        unconfirmed.removeAll { if case .mouse = $0.input { true } else { false } }
        switch KeyLane.recovery(witness, mark, pending: unconfirmed, limit: KeyLane.freshness,
                                age: { now.timeIntervalSince($0.typedAt) }, plain: { KeyLane.plain($0, table: table) }) {
        case .discard(let reason): return discard(on: pane, reason: reason)
        case .drop: return discard(on: pane)
        case .replay: break
        }
        for index in unconfirmed.indices {
            unconfirmed[index].after = index == 0 ? 0 : unconfirmed[index - 1].number
        }
        var result = KeyLane.Answered()
        if owed > 0 { result.burns.append(.init(pane: pane, number: owed)) }
        return result
    }
}
