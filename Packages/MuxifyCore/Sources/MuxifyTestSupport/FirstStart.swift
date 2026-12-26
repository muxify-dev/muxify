import Foundation

/// Starts `program` once, with no time limit, before a test starts it under one. macOS holds the first start of a new
/// program for a Gatekeeper check, and on a busy Mac that check took 59 s. A test that makes a copy of a program calls
/// this, so that its limits count only its own work.
public func firstStart(_ program: String, _ arguments: [String], environment: [String: String]? = nil) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    if let environment { process.environment = environment }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
}
