import Foundation

/// A permission that macOS checks for the Session Helper, not for Muxify, because the programs in the Panes run
/// under the helper (ADR 0108). The raw value is the name that `Muxify Session --check` prints.
public enum Grant: String, CaseIterable, Sendable {
    case localNetwork = "local-network"
    case accessibility
    case fullDiskAccess = "full-disk"

    /// Local Network is needed: without it ssh and database clients fail. The others serve some programs only.
    public var isNeeded: Bool { self == .localNetwork }
}

public enum GrantState: String, Sendable {
    case allowed, missing
}

/// What the Session Helper's `--check` printed, one line `<grant> <state>` for each grant.
public struct GrantReport: Equatable, Sendable {
    public var states: [Grant: GrantState]

    public init(states: [Grant: GrantState]) {
        self.states = states
    }

    /// Lines that name no known grant or state are ignored, so a newer helper's output still reads.
    public static func parse(_ helperOutput: String) -> GrantReport {
        var states: [Grant: GrantState] = [:]
        for line in helperOutput.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count == 2, let grant = Grant(rawValue: String(words[0])),
                  let state = GrantState(rawValue: String(words[1])) else { continue }
            states[grant] = state
        }
        return GrantReport(states: states)
    }
}
