import PaneCore

/// A tmux id with its sigil, parsed once where a request comes in.
extension PaneID: RawRepresentable, Codable {
    /// `%` and a number, as tmux writes it.
    public init?(rawValue: String) {
        guard rawValue.first == "%", rawValue.count > 1, rawValue.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.init(identifier: rawValue)
    }
}

extension WindowID: RawRepresentable, Codable {
    /// `@` and a number, as tmux writes it.
    public init?(rawValue: String) {
        guard rawValue.first == "@", rawValue.count > 1, rawValue.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.init(identifier: rawValue)
    }
}
