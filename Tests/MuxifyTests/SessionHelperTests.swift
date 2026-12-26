import Darwin
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The built Session Helper, run as `TmuxServer.invocation` runs it, on a throwaway server (ADR 0108). A program in a
/// Pane gets Local Network only while the app that owns the server runs, so the server must be the child of a helper
/// that is its own responsible process.
final class SessionHelperTests: XCTestCase {
    private typealias ResponsibleFor = @convention(c) (pid_t) -> pid_t
    private var directory: URL!
    private var socket: String { directory.appendingPathComponent("s").path }
    private var tmux = ""
    private var environment: [String: String] = [:]

    private var helper: String {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("Muxify Session Helper.app/Contents/MacOS/Muxify Session").path
    }

    override func setUpWithError() throws {
        tmux = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxsh-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        environment = ProcessInfo.processInfo.environment
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        environment["TMUX_TMPDIR"] = directory.path
        // The helper keeps its copies under HOME: here in the run's folder, not in the user's Library.
        environment["HOME"] = directory.path
        environment["SHELL"] = "/bin/sh"
    }

    override func tearDownWithError() throws {
        if let path = try? tmuxCommand(["display-message", "-p", "#{socket_path}"]).trimmingCharacters(in: .whitespacesAndNewlines),
           path == socket {
            _ = try? tmuxCommand(["kill-server"])
        }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Runs `command` through the helper, in the throwaway folder as `muxify` runs in the user's, and answers its exit
    /// status.
    @discardableResult
    private func throughHelper(_ command: [String], helper: String? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper ?? self.helper)
        process.currentDirectoryURL = directory
        process.arguments = [socket, tmux, "-u", "-S", socket, "-f", "/dev/null", "--"] + command
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func tmuxCommand(_ arguments: [String]) throws -> String {
        try CommandRunner().run(CommandInvocation(executable: tmux, arguments: ["-S", socket] + arguments), environment: environment)
    }

    private func serverPID() throws -> pid_t {
        try XCTUnwrap(pid_t(tmuxCommand(["display-message", "-p", "#{pid}"]).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return 0 }
        return pid_t(info.pbi_ppid)
    }

    private func executable(of pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "" }
        return String(cString: path)
    }

    /// The program that `pid` runs, compared through symlinks (ADR 0022): the kernel gives `/private/tmp/...` for a
    /// helper that the test bundle names `/tmp/...`.
    private var copies: String {
        // realpath, not resolvingSymlinksInPath: that one drops /private again.
        (realpath(directory.path, nil).map { String(cString: $0) } ?? directory.path) + "/Library/Application Support/Muxify/Session Helper"
    }

    /// Whether `pid` runs the helper from one of its copies, which no update of the app deletes.
    private func runsHelper(_ pid: pid_t) -> Bool {
        let path = executable(of: pid)
        return path.hasPrefix(copies + "/") && path.hasSuffix("/Muxify Session Helper.app/Contents/MacOS/Muxify Session")
    }

    private func running(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    func testANewSessionStartsTheServerUnderAHelperThatIsItsOwnResponsibleProcess() throws {
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"]), 0)
        let server = try serverPID()
        let owner = parent(of: server)
        XCTAssertTrue(runsHelper(owner), "the server's parent runs \(executable(of: owner)), not a copy in \(copies)")

        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"))
        let responsibleFor = unsafeBitCast(symbol, to: ResponsibleFor.self)
        XCTAssertEqual(responsibleFor(owner), owner, "the helper counts as the process that ran the command")
        XCTAssertEqual(responsibleFor(server), owner, "the server does not count as the helper")
    }

    // known-flake symptom: ^XCTAssertTrue failed
    // known-flake cause (likely): each test starts the helper from a copy that it has just made, and macOS holds the first
    //   start of a new program for a check. On a busy Mac the first owner then does not run in time.
    // known-flake remedy: look at the load of the Mac and let the retry pass. It is a regression when it fails on an idle
    //   Mac, or when the server's parent is not the Session Helper.
    // known-flake reruns: 2
    // known-flake seen: 2026-12-26 make test on the branch muxify-tests-wait-until-the-app-is-ready
    func testAnOwnerThatExitsBeforeServingGetsReplacedBeforeTheFirstSession() throws {
        let program = directory.appendingPathComponent("tmux")
        environment["TEST_TMUX"] = tmux
        try """
        #!/bin/sh
        case " $* " in
            *" -D "*) if mkdir "$TMUX_TMPDIR/first-owner" 2>/dev/null; then exit 1; fi ;;
        esac
        exec "$TEST_TMUX" "$@"
        """.write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        tmux = program.path
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"]), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("first-owner").path))
        let owner = parent(of: try serverPID())
        XCTAssertTrue(runsHelper(owner), "the server's parent runs \(executable(of: owner)), not the Session Helper")
    }

    /// The helper starts the owner through LaunchServices, which gives an app none of the caller's environment and starts
    /// it in `/`. The server still gets the caller's whole environment, and it does not keep the caller's folder.
    func testTheServerGetsTheCallersEnvironmentAndKeepsNoFolder() throws {
        environment["MUXIFY_HELPER_TEST"] = "a b=c"
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"]), 0)
        XCTAssertEqual(try tmuxCommand(["show-environment", "-g", "MUXIFY_HELPER_TEST"]), "MUXIFY_HELPER_TEST=a b=c\n")
        XCTAssertEqual(try tmuxCommand(["show-environment", "-g", "TMUX_TMPDIR"]), "TMUX_TMPDIR=\(directory.path)\n")

        var folder = proc_vnodepathinfo()
        let server = try serverPID()
        XCTAssertGreaterThan(proc_pidinfo(server, PROC_PIDVNODEPATHINFO, 0, &folder, Int32(MemoryLayout<proc_vnodepathinfo>.size)), 0)
        let path = withUnsafeBytes(of: folder.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        XCTAssertEqual(path, "/", "the server keeps the caller's folder")
    }

    func testCheckPrintsOneLineForEachGrant() throws {
        let output = try CommandRunner().run(CommandInvocation(executable: helper, arguments: ["--check"]), timeout: scaled(10),
                                             environment: environment)
        let lines = output.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.map { $0.split(separator: " ").first.map(String.init) }, Grant.allCases.map(\.rawValue), "the lines: \(lines)")
        let report = GrantReport.parse(output)
        XCTAssertEqual(Set(report.states.keys), Set(Grant.allCases), "a line is not '<grant> allowed|missing': \(lines)")
    }

    /// macOS reads a Pane's permissions from the owner's executable file. An update deletes the old app, and with it
    /// the helper inside it: an owner that ran from there left its Panes without Full Disk Access.
    // known-flake symptom: ^XCTAssertTrue failed - the server's parent runs /sbin/launchd,
    // known-flake cause (known): macOS holds the first start of a new program for a Gatekeeper check. On a busy Mac the
    //   check of the test's new copy took 59 s, by the system log. The helper waits 45 s for each owner, and then tmux
    //   starts the server without one, as it must.
    // known-flake remedy: look at the load of the Mac and let the retry pass. The test then takes about 90 s. It is a
    //   regression when it fails on an idle Mac, or much sooner than that.
    // known-flake reruns: 2
    // known-flake seen: 2026-12-26 make test on the branch muxify-tests-wait-until-the-app-is-ready
    func testTheOwnerKeepsItsExecutableWhenAnUpdateDeletesTheApp() throws {
        let app = directory.appendingPathComponent("Old.app/Contents/Helpers/Muxify Session Helper.app")
        try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: helper).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent(), to: app)
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"],
                                         helper: app.appendingPathComponent("Contents/MacOS/Muxify Session").path), 0)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("Old.app"))

        let owner = parent(of: try serverPID())
        XCTAssertTrue(runsHelper(owner), "the server's parent runs \(executable(of: owner)), not a copy in \(copies)")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable(of: owner)), "the owner's executable is gone")
    }

    func testACommandRemovesACopyThatNoProcessRuns() throws {
        let stale = URL(fileURLWithPath: copies).appendingPathComponent("0123abcd/Muxify Session Helper.app")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: stale.deletingLastPathComponent().path)
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"]), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.deletingLastPathComponent().path), "the old copy stayed")
        XCTAssertTrue(runsHelper(parent(of: try serverPID())), "the copy that runs was removed")
    }

    func testACommandThatStartsNoServerStartsNone() throws {
        XCTAssertNotEqual(try throughHelper(["list-sessions"]), 0)
        XCTAssertThrowsError(try tmuxCommand(["list-sessions"]), "a server runs")
    }

    func testTheServerAndItsHelperEndWithTheLastSession() throws {
        XCTAssertEqual(try throughHelper(["new-session", "-d", "-s", "work"]), 0)
        let server = try serverPID()
        let owner = parent(of: server)
        guard runsHelper(owner) else {
            return XCTFail("the server has no Session Helper parent (pid \(owner), \(executable(of: owner)))")
        }
        // The helper turns exit-empty on once the first Session exists; `-D` turned it off.
        eventually("exit-empty stays off") { (try? tmuxCommand(["show-options", "-sv", "exit-empty"]))?.hasPrefix("on") == true }
        _ = try tmuxCommand(["kill-session", "-t", "work"])
        eventually("the server outlived its last Session") { !running(server) }
        eventually("the helper outlived its server") { !running(owner) }
    }

    func testTwoCommandsAtOnceStartOneServer() throws {
        let group = DispatchGroup()
        let statuses = Statuses()
        for name in ["one", "two"] {
            DispatchQueue.global().async(group: group) { statuses.append((try? self.throughHelper(["new-session", "-d", "-s", name])) ?? -1) }
        }
        group.wait()
        XCTAssertEqual(statuses.all, [0, 0])
        let sessions = try tmuxCommand(["list-sessions", "-F", "#{session_name}"]).split(separator: "\n").sorted()
        XCTAssertEqual(sessions, ["one", "two"], "the two Sessions are on two servers")
        let owner = parent(of: try serverPID())
        XCTAssertTrue(runsHelper(owner), "the server's parent runs \(executable(of: owner)), not a copy in \(copies)")
    }
}

private final class Statuses: @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [Int32] = []
    func append(_ status: Int32) { lock.lock(); statuses.append(status); lock.unlock() }
    var all: [Int32] { lock.lock(); defer { lock.unlock() }; return statuses }
}
