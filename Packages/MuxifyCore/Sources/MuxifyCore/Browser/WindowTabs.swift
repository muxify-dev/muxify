import Foundation

/// One Tab of a Window.
public struct WindowTab: Hashable, Sendable {
    /// `about:blank` for an empty Tab.
    public var url: String
    /// Empty where the Mac has none.
    public var title: String

    public init(url: String, title: String = "") {
        self.url = url
        self.title = title
    }
}

/// The Tabs of a Window, in their order, as its tmux Window options hold them (ADR 0003). `@muxify_tabs` holds the URLs
/// with a space between them (URLs never contain spaces), and `@muxify_tab_titles` the titles as a JSON array in the
/// order of the URLs (ADR 0134).
public struct WindowTabs: Hashable, Sendable {
    public var tabs: [WindowTab]

    public static let titleLimit = 200

    public init(_ tabs: [WindowTab] = []) { self.tabs = tabs }

    /// `titles` with another count than `urls` are no titles.
    public init(urls: [String], titles: [String]) {
        let titles = titles.count == urls.count ? titles : urls.map { _ in "" }
        tabs = zip(urls, titles).map { WindowTab(url: $0, title: $1) }
    }

    /// Reads the option values as tmux holds them. `titles` that are not a JSON array of strings are no titles.
    init(urlsOption: String, titlesOption: String) {
        self.init(urls: urlsOption.split(separator: " ").map(String.init),
                  titles: (try? JSONDecoder().decode([String].self, from: Data(titlesOption.utf8))) ?? [])
    }

    public var urls: [String] { tabs.map(\.url) }

    /// The titles in the order of `urls`, or none when no Tab has a title.
    public var titles: [String] { tabs.contains { !$0.title.isEmpty } ? tabs.map(\.title) : [] }

    /// The value of each option; nil removes the option.
    var optionValues: [(option: String, value: String?)] {
        [(Tmux.tabsOption, tabs.isEmpty ? nil : urls.joined(separator: " ")), (Tmux.tabTitlesOption, titlesOptionValue)]
    }

    /// Each title cut to `titleLimit` characters. Nil when no Tab has a title.
    private var titlesOptionValue: String? {
        guard !titles.isEmpty, let data = try? JSONEncoder().encode(titles.map { String($0.prefix(Self.titleLimit)) }) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
