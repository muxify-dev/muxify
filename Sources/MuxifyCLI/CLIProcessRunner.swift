import Foundation
import MuxifyCore

struct CLICommandResult {
    let status: Int32
    let output: String
}

protocol CLICommandRunning {
    func run(_ command: String, arguments: [String], quiet: Bool) throws -> CLICommandResult
}

struct CLIProcessRunner: CLICommandRunning {
    func run(_ command: String, arguments: [String], quiet: Bool) throws -> CLICommandResult {
        // A tmux of another release than the server's can fail on it, so tmux runs the Server binary.
        // tmux runs as every local tmux command runs: through the Session Helper, so a server it starts has an owner
        // that outlives Muxify (ADR 0108).
        let invocation = command == "tmux"
            ? try TmuxServer.ofClient().invocation(arguments)
            : CommandInvocation(executable: "/usr/bin/env", arguments: [command] + arguments)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        let output = Pipe()
        process.standardOutput = output
        if quiet { process.standardError = FileHandle.nullDevice }
        let exit = try process.start()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return CLICommandResult(status: exit.wait().status, output: String(decoding: data, as: UTF8.self))
    }
}
