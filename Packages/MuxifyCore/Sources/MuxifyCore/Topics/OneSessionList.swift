import Foundation

/// The Sessions of several Environments as one list (ADR 0143), as the phone's Sessions view lists them (phone ADR
/// 0085): the most recent activity first, in an order that stays while the list is on screen. The list settles when
/// it comes on screen; then a new Session goes at the end, a gone Session leaves, and the Sessions of an Environment
/// that lists its first Sessions go in among the others by activity.
public enum OneSessionList {
    /// A running Session of a shown Environment.
    public struct Entry: Equatable, Sendable {
        public let environment: String
        /// The Environment's place in the Environment menu: Local first.
        public let rank: Int
        /// The Session's tmux id, which names it through a rename.
        public let session: String
        public let name: String
        /// tmux's `session_activity`.
        public let activity: Int

        public init(environment: String, rank: Int, session: String, name: String, activity: Int) {
            self.environment = environment
            self.rank = rank
            self.session = session
            self.name = name
            self.activity = activity
        }

        /// A tmux id is unique only on its server, so the key names the Environment too.
        public var key: String { environment + "\u{0}" + session }
    }

    /// The order the list keeps: its keys as last settled, and the Environments that listed Sessions then, so the
    /// first Sessions of an Environment are told from a new Session.
    public struct Frozen: Equatable, Sendable {
        public let environments: [String]
        public let keys: [String]
    }

    /// The most recent activity first; a tie goes to the Environment's rank, then to the name, then to the tmux id.
    public static func precedes(_ left: Entry, _ right: Entry) -> Bool {
        if left.activity != right.activity { return left.activity > right.activity }
        if left.rank != right.rank { return left.rank < right.rank }
        if left.name != right.name { return left.name < right.name }
        return left.session < right.session
    }

    /// The Sessions in the order they keep on screen: `frozen`'s order for those still there, then the new Sessions of
    /// the Environments it has seen, by activity. The Sessions of an Environment it has not seen go in among them by
    /// activity. With no frozen order, the Sessions by activity.
    public static func arrange(_ frozen: Frozen?, _ entries: [Entry]) -> [Entry] {
        let sorted = entries.sorted(by: precedes)
        guard let frozen else { return sorted }
        let seen = Set(frozen.environments)
        let place = Dictionary(frozen.keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let known = sorted.filter { seen.contains($0.environment) }
        let kept = known.filter { place[$0.key] != nil }.sorted { place[$0.key]! < place[$1.key]! }
        var arranged = kept + known.filter { place[$0.key] == nil }
        var from = 0
        for late in sorted where !seen.contains(late.environment) {
            from = arranged.indices.first { $0 >= from && precedes(late, arranged[$0]) } ?? arranged.count
            arranged.insert(late, at: from)
            from += 1
        }
        return arranged
    }

    /// The order to keep after `entries`. An Environment counts as seen only while it lists a Session, so one that
    /// listed none, or was hidden and shown again, puts its Sessions in by activity.
    public static func freeze(_ previous: Frozen?, _ entries: [Entry]) -> Frozen {
        let listing = entries.reduce(into: [String]()) { if !$0.contains($1.environment) { $0.append($1.environment) } }
        return Frozen(environments: listing, keys: arrange(previous, entries).map(\.key))
    }
}
