import Foundation

/// Decides which grants the Permissions window shows as needing attention, and when it opens itself. It remembers
/// across launches which grants it already opened the window for, so a grant that stays missing asks once.
public struct GrantWatch: Equatable, Sendable {
    /// The version of the list of grants. A build with a newer one opens the window once, so the user sees a grant
    /// that an earlier build did not have.
    public static let listVersion = 1

    /// The list version of the last launch that opened the window for it. 0 before any.
    public private(set) var seenListVersion: Int
    /// The grants that needed attention at the last check and that the window was opened for.
    public private(set) var shown: Set<Grant>

    public init(seenListVersion: Int = 0, shown: Set<Grant> = []) {
        self.seenListVersion = seenListVersion
        self.shown = shown
    }

    /// A grant needs attention when it is needed and missing in the helper, or optional and missing in the helper
    /// while Muxify itself has it: the user chose to give it to Muxify, so programs in a Session most likely want it.
    public static func needsAttention(_ grant: Grant, helper: GrantState?, muxifyHas: Bool) -> Bool {
        guard helper == .missing else { return false }
        return grant.isNeeded || muxifyHas
    }

    public static func attention(helper: GrantReport, muxify: GrantReport) -> Set<Grant> {
        Set(Grant.allCases.filter {
            needsAttention($0, helper: helper.states[$0], muxifyHas: muxify.states[$0] == .allowed)
        })
    }

    /// Takes one check's result and answers whether the window opens now: at the first check of a build with a newer
    /// list, and when a grant newly needs attention. A grant that is fine again is forgotten, so losing it again
    /// opens the window again.
    public mutating func observe(helper: GrantReport, muxify: GrantReport) -> Bool {
        let attention = Self.attention(helper: helper, muxify: muxify)
        let opens = seenListVersion < Self.listVersion || !attention.subtracting(shown).isEmpty
        seenListVersion = Self.listVersion
        shown = attention
        return opens
    }
}

extension GrantWatch {
    private static let versionKey = "permissionsListVersion"
    private static let shownKey = "permissionsShown"

    public init(defaults: UserDefaults) {
        self.init(seenListVersion: defaults.integer(forKey: Self.versionKey),
                  shown: Set((defaults.stringArray(forKey: Self.shownKey) ?? []).compactMap(Grant.init(rawValue:))))
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(seenListVersion, forKey: Self.versionKey)
        defaults.set(shown.map(\.rawValue).sorted(), forKey: Self.shownKey)
    }
}
