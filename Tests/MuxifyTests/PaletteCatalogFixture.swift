import Foundation
@testable import MuxifyCore

extension PaletteCatalog {
    /// A catalog of one machine, from the lists that a test names.
    init(windows: [TmuxWindow], agents: [Agent], sessionPaths: [SessionPath] = [], selectedWindowID: String? = nil,
         homeDirectory: String = NSHomeDirectory(), board: BoardModel? = nil, records: [TopicRecord] = [],
         lastWindowByGroup: [TopicGroupID: String] = [:], visits: VisitLog = VisitLog(), now: Date, commands: [PaletteCommand] = [],
         commandRuns: [PaletteCommand: Date] = [:], agentMarks: [String: AgentMark] = [:]) {
        self.init(machine: PaletteMachine(windows: windows, agents: agents, records: records, sessionPaths: sessionPaths,
                                          homeDirectory: homeDirectory, visits: visits),
                  selectedWindowID: selectedWindowID, board: board, lastWindowByGroup: lastWindowByGroup, now: now, commands: commands,
                  commandRuns: commandRuns, agentMarks: agentMarks)
    }
}
