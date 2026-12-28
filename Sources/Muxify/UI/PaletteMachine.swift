import Foundation
import MuxifyCore

/// One machine as the Command Palettes read it: what runs there, where a Session can start, and what its Host can do.
/// The palette reads a machine only through this value, so a list does not depend on which Environment is active.
struct PaletteMachine {
    /// Its name and its Host state.
    var environment = CardEnvironment(name: CardEnvironment.localName, isLocal: true)
    var features: EnvironmentFeatures = []
    var windows: [TmuxWindow]
    var agents: [Agent]
    /// Every Topic record, for the Settled rows.
    var records: [TopicRecord] = []
    var sessionPaths: [SessionPath] = []
    /// The folders where a new folder becomes a SessionPath, in Config order.
    var sessionPathParents: [SessionPathParent] = []
    /// Its folders are not known yet: `sessionPaths` holds the last saved ones, or none.
    var isReadingFolders = false
    /// Resolves the Sessions' paths on this machine.
    var folders: FolderResolver = .local
    var homeDirectory = NSHomeDirectory()
    var visits = VisitLog()
    /// Gives each Agent the name that the Config gives it.
    var config = Config()
}

extension PaletteMachine {
    /// The Active Environment.
    @MainActor init(_ store: WorkspaceStore) {
        self.init(environment: store.ownCardEnvironment, features: store.link.features, windows: store.windowsWithActivity,
                  agents: store.agents, records: store.records,
                  sessionPaths: store.sessionPaths, sessionPathParents: store.sessionPathParents, folders: store.folders,
                  homeDirectory: store.homeDirectory, visits: store.visits, config: store.config)
    }

    /// Another shown Environment, read with no visit.
    @MainActor init(_ shown: ShownEnvironment) {
        self.init(environment: CardEnvironment(shown), features: shown.features, windows: shown.windowsWithActivity, agents: shown.agents,
                  records: shown.contents.records, sessionPaths: shown.sessionPaths, sessionPathParents: shown.sessionPathParents,
                  isReadingFolders: shown.isReadingFolders, folders: shown.link.isOnThisMac ? .local : .remote(shown.sessionPaths),
                  homeDirectory: shown.homeDirectory, config: shown.config)
    }

    /// Why nothing can be made here now with `feature`, or nil when it can. Muxify uses no other machine in its place.
    func refusal(for feature: EnvironmentFeatures) -> String? {
        let name = environment.name
        switch environment.state {
        case .live: return features.contains(feature) ? nil : "\(name) does not offer this."
        case .connecting: return "Connecting to \(name)…"
        case .sessionsOnly(let reason): return "Muxify can make nothing on \(name): \(reason.reason)."
        case .reconnecting, .refused, .unreachable: return environment.state.words(of: name)
        }
    }
}
