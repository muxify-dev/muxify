import XCTest
@testable import MuxifyCore

/// The lookup of git's real binary when `git` on PATH is Apple's `/usr/bin/git` shim, with `xcrun --find git` faked.
final class GitBinaryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-git-binary-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { [folder] in try? FileManager.default.removeItem(at: folder!) }
    }

    /// An executable named `git` in `name`.
    private func program(in name: String) throws -> String {
        let directory = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("git").path
        try "#!/bin/sh\necho \(name)\n".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        return file
    }

    private func binary(path: String, find: @escaping @Sendable () throws -> String) -> GitBinary {
        let binary = GitBinary(path: { path }, find: find, folder: folder.appendingPathComponent("link"))
        binary.lookUp()
        return binary
    }

    func testTheShimGivesTheRealBinaryAndScriptsResolveOnlyGitToIt() throws {
        #if os(macOS)
        let real = try program(in: "xcode")
        let git = binary(path: "/usr/bin:/bin") { real + "\n" }

        XCTAssertEqual(git.binary, real)
        XCTAssertEqual(git.executable, real)
        let environment = try XCTUnwrap(git.environment(["PATH": "/usr/bin:/bin", "LANG": "C"]))
        let link = folder.appendingPathComponent("link").path
        XCTAssertEqual(environment, ["PATH": link + ":/usr/bin:/bin", "LANG": "C"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: link), ["git"])
        let resolved = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", "command -v git; command -v awk; git"]),
                                               environment: environment)
        XCTAssertEqual(resolved, "\(link)/git\n/usr/bin/awk\nxcode\n")

        // A link the system cleared from the temporary folder is made again.
        try FileManager.default.removeItem(atPath: link)
        XCTAssertEqual(git.binary, real)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link + "/git"), real)
        #endif
    }

    func testAGitBeforeTheShimOnPathIsKept() throws {
        let brew = try program(in: "brew")
        let looked = Looked()
        let git = binary(path: (brew as NSString).deletingLastPathComponent + ":/usr/bin:/bin") {
            looked.mark()
            return "/Applications/Xcode.app/Contents/Developer/usr/bin/git"
        }

        XCTAssertFalse(looked.value)
        XCTAssertNil(git.binary)
        XCTAssertEqual(git.executable, "/usr/bin/git")
        XCTAssertNil(git.environment(["PATH": "/usr/bin:/bin"]))
    }

    func testAFailedLookupKeepsTodaysGit() {
        let git = binary(path: "/usr/bin:/bin") { throw TmuxError.failed(status: 1, stderr: "xcrun: error: unable to find utility \"git\"") }

        XCTAssertNil(git.binary)
        XCTAssertEqual(git.executable, "/usr/bin/git")
        XCTAssertNil(git.environment(["PATH": "/usr/bin:/bin"]))
    }

    func testABinaryGoneLaterGivesTodaysGitBack() throws {
        #if os(macOS)
        let real = try program(in: "xcode")
        let git = binary(path: "/usr/bin:/bin") { real }
        XCTAssertEqual(git.binary, real)

        try FileManager.default.removeItem(atPath: real)

        XCTAssertNil(git.binary)
        XCTAssertEqual(git.executable, "/usr/bin/git")
        XCTAssertNil(git.environment(["PATH": "/usr/bin:/bin"]))
        #endif
    }

    private final class Looked: @unchecked Sendable {
        private let lock = NSLock()
        private var looked = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return looked }
        func mark() { lock.lock(); looked = true; lock.unlock() }
    }
}
