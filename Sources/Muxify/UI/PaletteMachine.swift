import Foundation
import MuxifyCore

/// One machine as the Command Palettes read it: what runs there, where a Session can start, and what its Host can do.
/// The palette reads a machine only through this value, so a list does not depend on which Environment is active.
struct PaletteMachine {
    var features: EnvironmentFeatures = []
    var windows: [TmuxWindow]
    var agents: [Agent]
    /// Every Topic record, for the Settled rows.
    var records: [TopicRecord] = []
    var sessionPaths: [SessionPath] = []
    /// The folders where a new folder becomes a SessionPath, in Config order.
    var sessionPathParents: [SessionPathParent] = []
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
        self.init(features: store.link.features, windows: store.windowsWithActivity, agents: store.agents, records: store.records,
                  sessionPaths: store.sessionPaths, sessionPathParents: store.sessionPathParents, folders: store.folders,
                  homeDirectory: store.homeDirectory, visits: store.visits, config: store.config)
    }
}
