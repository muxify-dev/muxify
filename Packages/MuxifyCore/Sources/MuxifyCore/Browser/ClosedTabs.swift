import Foundation

/// A closed Tab, and its place among the Tabs at its close.
public struct ClosedTab: Codable, Hashable, Sendable {
    public let tab: WindowTab
    public let index: Int

    public init(tab: WindowTab, index: Int) {
        self.tab = tab
        self.index = index
    }
}

/// The Tabs that one Close took out. Reopen Closed Tab brings all of them back.
public struct ClosedTabs: Codable, Hashable, Sendable {
    /// The id that the client gave the Close.
    public let id: UUID
    public var tabs: [ClosedTab]

    /// A Window keeps this many Closes.
    public static let countLimit = 20

    public init(id: UUID, tabs: [ClosedTab]) {
        self.id = id
        self.tabs = tabs
    }

    /// How many of its Tabs a Window has room for.
    public var keptCount: Int { [self].limited.first?.tabs.count ?? 0 }
}

extension [ClosedTabs] {
    /// The most bytes of the option's value, so it fits in one tmux command whatever is in the titles.
    static let byteLimit = 8192

    /// The value of `@muxify_closed_tabs`; nil removes the option.
    var optionValue: String? { isEmpty ? nil : String(decoding: json, as: UTF8.self) }

    init(optionValue: String) {
        self = (try? JSONDecoder().decode([ClosedTabs].self, from: Data(optionValue.utf8))) ?? []
    }

    /// The Closes that a Window keeps: the newest ones that fit. The newest one stays when it is too long alone: it loses
    /// its titles, then the Tabs at its end.
    var limited: [ClosedTabs] {
        var kept = Array(suffix(ClosedTabs.countLimit))
        while kept.count > 1, !kept.fits { kept.removeFirst() }
        guard var newest = kept.last, !kept.fits else { return kept }
        newest.tabs = newest.tabs.map { ClosedTab(tab: WindowTab(id: $0.tab.id, url: $0.tab.url), index: $0.index) }
        while !newest.tabs.isEmpty, ![newest].fits { newest.tabs.removeLast() }
        return [newest]
    }

    /// tmux gets four bytes for each `'`.
    private var fits: Bool { json.reduce(0) { $0 + ($1 == UInt8(ascii: "'") ? 4 : 1) } <= Self.byteLimit }

    private var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data("[]".utf8)
    }
}
