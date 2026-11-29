import Foundation
import MuxifyCore

/// `agent approval`: the waiting hook of an Agent's Extension. It offers the Approval to the Chat Views that show the
/// conversation and prints the answer's decision. Every failure gives the Approval to the terminal: no output, status 0,
/// so the Agent asks there as it does without Muxify.
struct ApprovalInvocation: Equatable {
    var agent: AgentKind
    var timeout: TimeInterval?
    var paths: MuxifyPaths

    func run() {
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        guard let hook = ApprovalHook(agent: agent, payload: payload, timeout: timeout, folders: ApprovalFolders(state: paths.state),
                                      ledger: RequestLedger(paths: paths)),
              let decision = hook.run()
        else { return }
        print(decision)
    }
}
