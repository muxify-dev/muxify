import Foundation
import MuxifyCore

/// The Environments that this Mac shows (ADR 0144): the show switches of the Environment menu. Every App Window shows
/// the same ones, and the Location of each is on one of them. It keeps names, so a Remote Environment that the Config
/// removes is not shown, and one that comes back with its name is shown again.
struct ShownEnvironmentNames: Equatable {
    var showsLocal: Bool
    /// The shown Remote Environments, by name.
    var remotes: Set<String>

    /// The shown Environments that `configured` has, nil for Local, in the Environment menu's order: Local, then the
    /// Config's order. Never empty: with none of them left, Local.
    func environments(in configured: [RemoteEnvironment]) -> [RemoteEnvironment?] {
        let shown = (showsLocal ? [nil] : []) + configured.filter { remotes.contains($0.name) }.map(Optional.some)
        return shown.isEmpty ? [nil] : shown
    }

    /// The switches with `name`'s turned over; nil when that would hide the last shown Environment of `configured`.
    func toggling(_ name: String?, in configured: [RemoteEnvironment]) -> ShownEnvironmentNames? {
        var next = self
        if let name {
            if next.remotes.remove(name) == nil { next.remotes.insert(name) }
        } else {
            next.showsLocal.toggle()
        }
        let left = (next.showsLocal ? 1 : 0) + configured.filter { next.remotes.contains($0.name) }.count
        return left == 0 ? nil : next
    }

    private static let localKey = "shownLocalEnvironment"
    private static let remotesKey = "shownRemoteEnvironments"

    /// The switches that `defaults` keeps. Before any switch was turned, only the Environment of the App Window that
    /// was focused last is shown, as the one Environment that the app opened at launch: nothing changes until the user
    /// shows another.
    init(defaults: UserDefaults, remembered: String?) {
        if let remotes = defaults.stringArray(forKey: Self.remotesKey) {
            self.init(showsLocal: defaults.object(forKey: Self.localKey) as? Bool ?? true, remotes: Set(remotes))
        } else {
            self.init(showsLocal: remembered == nil, remotes: Set([remembered].compactMap { $0 }))
        }
    }

    init(showsLocal: Bool, remotes: Set<String>) {
        self.showsLocal = showsLocal
        self.remotes = remotes
    }

    func save(to defaults: UserDefaults) {
        defaults.set(showsLocal, forKey: Self.localKey)
        defaults.set(remotes.sorted(), forKey: Self.remotesKey)
    }
}
