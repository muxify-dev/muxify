import Foundation

/// A hand-configured SSH destination. The selected Environment is UI state,
/// not part of the Config.
public struct RemoteEnvironment: Equatable, Identifiable {
    public let name: String
    public let host: String
    public let username: String
    /// Nil lets SSH config supply the port (OpenSSH otherwise defaults to 22).
    public var port: Int?
    public var identityFile: String?
    public var forwardAgent = true

    public var id: String { name }

    /// Whether `machine`, the short name of a machine, names this Environment's: it is the Environment's name or the first
    /// label of its SSH address, in any case. An SSH alias counts as it is written in the Config.
    public func isOn(machine: String) -> Bool {
        name.caseInsensitiveCompare(machine) == .orderedSame || Self.isName(machine, ofMachineAt: host)
    }

    /// Whether `name` is the address or its first label. The labels of an IPv4 address are numbers, which name no machine.
    public static func isName(_ name: String, ofMachineAt address: String) -> Bool {
        guard !name.isEmpty else { return false }
        let labels = address.split(separator: ".").map(String.init)
        let short = labels.allSatisfy { Int($0) != nil } ? nil : labels.first
        return [address, short].compactMap(\.self).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}
