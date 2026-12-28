import Foundation

/// One Tab of a Window.
public struct WindowTab: Hashable, Sendable {
    /// The same on every client, for as long as the Tab lives.
    public let id: UUID
    /// `about:blank` for an empty Tab.
    public let url: String
    /// Empty where the Mac has none.
    public let title: String

    public static let titleLimit = 200
    /// The longest address, in bytes, that a Window takes. tmux takes about 16 KB in one command.
    public static let urlLimit = 4096

    public init(id: UUID, url: String, title: String = "") {
        self.id = id
        self.url = url
        self.title = String(title.prefix(Self.titleLimit))
    }

    /// Whether a Window can hold `url` for its clients: a page's address, short enough, with no space, which separates
    /// the addresses in `@muxify_tabs`.
    public static func canShare(_ url: String) -> Bool {
        !url.isEmpty && url != "about:blank" && url.utf8.count <= urlLimit
            && !url.unicodeScalars.contains { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7f }
    }
}

extension WindowTab: Codable {
    private enum CodingKeys: String, CodingKey { case id, url, title }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), url: try values.decode(String.self, forKey: .url),
                  title: try values.decodeIfPresent(String.self, forKey: .title) ?? "")
    }
}

/// The Tabs of a Window, in their order, which all clients share (ADR 0148).
public struct WindowTabs: Hashable, Sendable {
    public var tabs: [WindowTab]
    /// The last Closes, the newest last.
    public var closed: [ClosedTabs]
    /// Goes up with each write of a `WindowTabEditor`; 0 for a Window that none has written.
    public var revision: Int

    public init(_ tabs: [WindowTab] = [], closed: [ClosedTabs] = [], revision: Int = 0) {
        self.tabs = tabs
        self.closed = closed
        self.revision = revision
    }

    /// The Tabs of a Window that has no ids: each gets the id that every client gives it. `titles` with another count
    /// than `urls` are no titles.
    public init(urls: [String], titles: [String], window: String) {
        self.init(urls: urls, titles: titles, known: [], window: window)
    }

    /// `known` are the ids of the Tabs that a `WindowTabEditor` wrote last. A Tab with one of their addresses keeps its id.
    private init(urls: [String], titles: [String], known: [(url: String, id: UUID)], window: String) {
        var left = Dictionary(grouping: known, by: \.url).mapValues { $0.map(\.id) }
        let kept = urls.map { url in left[url]?.isEmpty == false ? left[url]?.removeFirst() : nil }
        var used = Set(known.map(\.id))
        let titles = titles.count == urls.count ? titles : urls.map { _ in "" }
        self.init(urls.indices.map { index in
            let id = kept[index] ?? Self.derivedID(window: window, url: urls[index], not: used)
            used.insert(id)
            return WindowTab(id: id, url: urls[index], title: titles[index])
        })
    }

    /// The hash of the Window, the address and the first number that gives an unused id, so equal addresses count up.
    private static func derivedID(window: String, url: String, not used: Set<UUID>) -> UUID {
        for number in 0... {
            let hex = Array(SHA256.hex(Data("\(window) \(number) \(url)".utf8)))
            let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }
            if let id = UUID(uuidString: parts.joined(separator: "-")), !used.contains(id) { return id }
        }
        fatalError("no number gives an unused id")
    }

    /// Nil while no edit has changed the Tabs.
    var pushedRevision: Int? { revision > 0 ? revision : nil }

    public var urls: [String] { tabs.map(\.url) }

    /// The titles in the order of `urls`, or none when no Tab has a title.
    public var titles: [String] { tabs.contains { !$0.title.isEmpty } ? tabs.map(\.title) : [] }
}

extension WindowTabs: Codable {
    private enum CodingKeys: String, CodingKey { case tabs, closed, revision }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try values.decode([WindowTab].self, forKey: .tabs), closed: try values.decodeIfPresent([ClosedTabs].self, forKey: .closed) ?? [],
                  revision: try values.decode(Int.self, forKey: .revision))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(tabs, forKey: .tabs)
        if !closed.isEmpty { try values.encode(closed, forKey: .closed) }
        try values.encode(revision, forKey: .revision)
    }
}

extension WindowTabs {
    /// The tmux Window options that hold the Tabs, as tmux gives them (ADR 0003). An older Muxify reads and writes only
    /// `urls` and `titles`.
    struct Options: Hashable {
        /// `@muxify_tabs`: the addresses, with a space between them.
        var urls: String
        /// `@muxify_tab_titles`: a JSON array in the order of the addresses (ADR 0134).
        var titles: String
        /// `@muxify_tab_ids`: the ids in the order of `copy`, with a space between them.
        var ids: String
        /// `@muxify_tabs_copy`: `urls` as the last `WindowTabEditor` wrote them.
        var copy: String
        /// `@muxify_tabs_rev`
        var revision: String
        /// `@muxify_closed_tabs`: `closed` as JSON.
        var closed: String

        static let names = [Tmux.tabsOption, Tmux.tabTitlesOption, Tmux.tabIDsOption, Tmux.tabsCopyOption, Tmux.tabsRevisionOption,
                            Tmux.closedTabsOption]

        /// `values` in the order of `names`.
        init?(_ values: [String]) {
            guard values.count == Self.names.count else { return nil }
            (urls, titles, ids, copy, revision, closed) = (values[0], values[1], values[2], values[3], values[4], values[5])
        }

        /// Whether the ids belong to the addresses: false when an older Muxify wrote the addresses, or nothing wrote ids.
        var hasIDs: Bool { urls == copy && ids.split(separator: " ").count == urls.split(separator: " ").count }
    }

    init(window: String, options: Options) {
        let urls = options.urls.split(separator: " ").map(String.init)
        let ids = options.ids.split(separator: " ").compactMap { UUID(uuidString: String($0)) }
        // tmux gives nothing for a format that takes it too long, so an empty copy of written Tabs is a copy that a
        // loaded machine lost.
        let written = options.copy.isEmpty && ids.count == urls.count ? urls : options.copy.split(separator: " ").map(String.init)
        self.init(urls: urls, titles: (try? JSONDecoder().decode([String].self, from: Data(options.titles.utf8))) ?? [],
                  known: written.count == ids.count ? Array(zip(written, ids)) : [], window: window)
        revision = Int(options.revision) ?? 0
        closed = [ClosedTabs](optionValue: options.closed)
    }

    /// The value of each option that an older Muxify also writes; nil removes the option.
    var sharedOptionValues: [(option: String, value: String?)] {
        [(Tmux.tabsOption, tabs.isEmpty ? nil : urls.joined(separator: " ")), (Tmux.tabTitlesOption, titlesOptionValue)]
    }

    var idsOptionValue: String? { tabs.isEmpty ? nil : tabs.map(\.id.uuidString).joined(separator: " ") }

    private var titlesOptionValue: String? {
        guard !titles.isEmpty, let data = try? JSONEncoder().encode(titles) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
