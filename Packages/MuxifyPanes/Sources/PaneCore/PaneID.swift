public struct PaneID: Hashable, Sendable {
    public let rawValue: String

    package init(identifier: String) {
        rawValue = identifier
    }
}

public struct WindowID: Hashable, Sendable {
    public let rawValue: String

    package init(identifier: String) {
        rawValue = identifier
    }
}
