import XCTest
@testable import MuxifyCore

/// The Host CLI install with a real `sh` (and `dash` where there is one), a temporary HOME, a PATH of only the tools
/// it may use, and a `file://` base URL whose assets are small scripts that print a version line.
final class HostCLIScriptTests: XCTestCase {
    private let published = "muxify abc1234 200"
    private var root = ""
    private var home: String { root + "/home" }
    private var tools: String { root + "/tools" }
    private var assets: String { root + "/assets" }
    private var installed: String { home + "/.local/bin/muxify" }
    /// The run's stand-in for Muxify.app's own `muxify`, the script's `$2`.
    private var bundled: String { root + "/Applications/Muxify.app/Contents/Resources/bin/muxify" }
    private var shells: [String] {
        ["/bin/sh", "/bin/dash"].filter(FileManager.default.isExecutableFile(atPath:))
    }

    override func setUpWithError() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-host-cli-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = String(cString: realpath(made.path, nil))
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root) }
    }

    /// A fresh HOME, tools folder and assets for one run.
    /// With `slow`, every download waits a moment first, so two runs at once overlap.
    private func reset(curl: Bool = true, slow: Bool = false) throws {
        let fm = FileManager.default
        for folder in [home, tools, assets] {
            try? fm.removeItem(atPath: folder)
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        for tool in ["sh", "uname", "tr", "readlink", "mkdir", "rm", "mv", "chmod", "find"] + (curl && !slow ? ["curl"] : []) {
            let real = try XCTUnwrap(Self.which(tool), "no \(tool)")
            try fm.createSymbolicLink(atPath: "\(tools)/\(tool)", withDestinationPath: real)
        }
        if curl && slow {
            let real = try XCTUnwrap(Self.which("curl"), "no curl")
            try write("#!/bin/sh\n/bin/sleep 0.3\nexec \(real) \"$@\"\n", to: "\(tools)/curl", mode: 0o755)
        }
        try write(published + "\n", to: "\(assets)/version")
        for asset in ["muxify-darwin-arm64", "muxify-linux-aarch64", "muxify-linux-x86_64"] {
            try executable(printing: published, at: "\(assets)/\(asset)")
        }
    }

    private static func which(_ tool: String) -> String? {
        ["/bin", "/usr/bin"].map { "\($0)/\(tool)" }.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private func write(_ text: String, to path: String, mode: Int = 0o644) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }

    private func executable(printing line: String, at path: String) throws {
        try write("#!/bin/sh\necho '\(line)'\n", to: path, mode: 0o755)
    }

    /// Replaces the tools' `uname` with one that names this machine.
    private func machine(_ os: String, _ arch: String) throws {
        try FileManager.default.removeItem(atPath: "\(tools)/uname")
        try write("#!/bin/sh\ncase $1 in -s) echo \(os) ;; -m) echo \(arch) ;; esac\n", to: "\(tools)/uname", mode: 0o755)
    }

    private func run(_ shell: String, bundle: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let arguments = ["-c", HostCLI.script, "muxify", "file://\(assets)/", bundle ?? bundled]
        let output = try CommandRunner().run(CommandInvocation(executable: shell, arguments: arguments),
                                             environment: ["HOME": home, "PATH": tools])
        XCTAssertEqual(output.filter { $0 == "\n" }.count, 1, "one result line: \(output)", file: file, line: line)
        return output.trimmingCharacters(in: .newlines)
    }

    private func versionLine(_ path: String) throws -> String {
        try CommandRunner().run(CommandInvocation(executable: path, arguments: ["--version"])).trimmingCharacters(in: .newlines)
    }

    /// The run's temp files in `~/.local/bin`.
    private var temps: [String] {
        let dir = (installed as NSString).deletingLastPathComponent
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("muxify.new") }.sorted()
    }

    private var leftover: Bool { !temps.isEmpty }

    func testNoMuxifyInstallsThePublishedOne() throws {
        for shell in shells {
            try reset()
            XCTAssertEqual(try run(shell), "installed abc1234 200", shell)
            XCTAssertEqual(try versionLine(installed), published, shell)
            XCTAssertFalse(leftover, shell)
        }
    }

    func testTwoInstallsAtOnceEachEndWithTheirOwnDownload() throws {
        for shell in shells {
            try reset(slow: true)
            let outputs = Outputs()
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                let arguments = ["-c", HostCLI.script, "muxify", "file://\(assets)/", bundled]
                let output = (try? CommandRunner().run(CommandInvocation(executable: shell, arguments: arguments),
                                                       environment: ["HOME": home, "PATH": tools])) ?? "threw"
                outputs.set(index, output.trimmingCharacters(in: .newlines))
            }
            XCTAssertEqual(outputs.all, ["installed abc1234 200", "installed abc1234 200"], shell)
            XCTAssertEqual(try versionLine(installed), published, shell)
            XCTAssertEqual(temps, [], shell)
        }
    }

    private final class Outputs: @unchecked Sendable {
        private let lock = NSLock()
        private var lines = ["", ""]
        var all: [String] { lock.withLock { lines } }
        func set(_ index: Int, _ line: String) { lock.withLock { lines[index] = line } }
    }

    func testAnotherRunsTempFileIsLeftAndOneOlderThanADayIsRemoved() throws {
        let dir = (installed as NSString).deletingLastPathComponent
        try reset()
        try write("partial", to: "\(dir)/muxify.new.11111")
        try write("partial", to: "\(dir)/muxify.new.22222")
        try write("partial", to: "\(dir)/muxify.new")
        let twoDaysAgo = Date().addingTimeInterval(-2 * 24 * 3600)
        for old in ["muxify.new.22222", "muxify.new"] {
            try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: "\(dir)/\(old)")
        }
        XCTAssertEqual(try run("/bin/sh"), "installed abc1234 200")
        XCTAssertEqual(try versionLine(installed), published)
        XCTAssertEqual(temps, ["muxify.new.11111"])
        XCTAssertEqual(try String(contentsOfFile: "\(dir)/muxify.new.11111", encoding: .utf8), "partial")
    }

    /// The answer for each installed `muxify`: an older one, an unstamped build and one whose `--version` exits 2 are
    /// updated, the same one is current, and a newer one is kept as it is.
    func testTheInstalledVersionDecidesTheAnswer() throws {
        let cases: [(installed: String, answer: String)] = [
            ("echo 'muxify old1234 100'", "updated old1234 100 -> abc1234 200"),
            ("echo 'muxify dev 0'", "updated dev 0 -> abc1234 200"),
            ("echo 'usage: muxify <command>'\nexit 2", "updated unknown -> abc1234 200"),
            ("echo '\(published)'", "current abc1234 200"),
            ("echo 'muxify new1234 300'", "kept new1234 300 (newer than abc1234 200)"),
        ]
        for (script, answer) in cases {
            for shell in shells {
                let name = "\(shell): \(answer)"
                try reset()
                try write("#!/bin/sh\n\(script)\n", to: installed, mode: 0o755)
                let before = try Data(contentsOf: URL(fileURLWithPath: installed))
                XCTAssertEqual(try run(shell), answer, name)
                if answer.hasPrefix("updated") {
                    XCTAssertEqual(try versionLine(installed), published, name)
                } else {
                    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: installed)), before, name)
                }
                XCTAssertFalse(leftover, name)
            }
        }
    }

    func testAnOlderOneOnThePathIsLeftAndOneIsInstalledInLocalBin() throws {
        try reset()
        try executable(printing: "muxify old1234 100", at: "\(tools)/muxify")
        let before = try String(contentsOfFile: "\(tools)/muxify", encoding: .utf8)
        XCTAssertEqual(try run("/bin/sh"), "updated old1234 100 -> abc1234 200")
        XCTAssertEqual(try String(contentsOfFile: "\(tools)/muxify", encoding: .utf8), before)
        XCTAssertEqual(try versionLine(installed), published)
    }

    // known-flake symptom: The tmux command timed out
    // known-flake cause (guess): the script starts programs that the test has just written, and macOS holds the first
    //   start of a new program for a check. On a busy Mac this can take longer than the 10 s that the command may run (#334).
    // known-flake remedy: look at the load of the Mac and let the retry pass. It is a regression when it fails on an idle
    //   Mac, or with another message than the timeout.
    // known-flake reruns: 2
    // known-flake seen: 2026-12-26 make test on the branch muxify-tests-wait-until-the-app-is-ready
    func testOneInsideAMuxifyAppIsSkipped() throws {
        for shell in shells {
            try reset()
            try? FileManager.default.removeItem(atPath: "\(root)/Applications")
            try executable(printing: "muxify old1234 100", at: bundled)
            try machine("Darwin", "arm64")
            // The bundle path itself, the phone's last step.
            XCTAssertEqual(try run(shell), "skipped: app bundle \(bundled)", shell)
            // Install Command Line Tool's link in ~/.local/bin.
            try FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: installed, withDestinationPath: bundled)
            XCTAssertEqual(try run(shell, bundle: "/nonexistent"), "skipped: app bundle \(bundled)", shell)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: installed), bundled, shell)
            XCTAssertEqual(try versionLine(bundled), "muxify old1234 100", shell)
        }
    }

    func testTheMacsMuxifyAppSeenFromALinuxMachineDoesNotCount() throws {
        for shell in shells {
            try reset()
            // OrbStack mounts the Mac's /Applications in its Linux machines.
            try executable(printing: "muxify old1234 100", at: bundled)
            try machine("Linux", "aarch64")
            XCTAssertEqual(try run(shell), "installed abc1234 200", shell)
            XCTAssertEqual(try versionLine(installed), published, shell)
        }
    }

    func testNeitherCurlNorWgetFails() throws {
        for shell in shells {
            try reset(curl: false)
            XCTAssertEqual(try run(shell), "failed: neither curl nor wget", shell)
            XCTAssertFalse(FileManager.default.fileExists(atPath: installed), shell)
        }
    }

    func testWgetIsUsedWithoutCurl() throws {
        let curl = try XCTUnwrap(Self.which("curl"))
        try reset(curl: false)
        // wget -q -O <file> <url>, served by curl because wget does not read file:// URLs.
        try write("#!/bin/sh\n[ \"$1 $2\" = '-q -O' ] || exit 9\nexec \(curl) -fsSL -o \"$3\" \"$4\"\n", to: "\(tools)/wget", mode: 0o755)
        XCTAssertEqual(try run("/bin/sh"), "installed abc1234 200")
        XCTAssertEqual(try versionLine(installed), published)
    }

    func testAnUnknownMachineFails() throws {
        for shell in shells {
            try reset()
            try machine("Linux", "riscv64")
            XCTAssertEqual(try run(shell), "failed: no Host CLI for linux riscv64", shell)
            XCTAssertFalse(FileManager.default.fileExists(atPath: installed), shell)
        }
    }

    func testALinuxMachineGetsItsAsset() throws {
        try reset()
        try machine("Linux", "x86_64")
        for other in ["muxify-darwin-arm64", "muxify-linux-aarch64"] {
            try FileManager.default.removeItem(atPath: "\(assets)/\(other)")
        }
        XCTAssertEqual(try run("/bin/sh"), "installed abc1234 200")
    }

    func testADownloadWithTheWrongVersionFailsAndKeepsTheOldOne() throws {
        for shell in shells {
            try reset()
            for asset in ["muxify-darwin-arm64", "muxify-linux-aarch64", "muxify-linux-x86_64"] {
                try executable(printing: "muxify abc1234 199", at: "\(assets)/\(asset)")
            }
            try executable(printing: "muxify old1234 100", at: installed)
            let before = try Data(contentsOf: URL(fileURLWithPath: installed))
            let output = try run(shell)
            XCTAssertTrue(output.hasPrefix("failed: muxify-"), output)
            XCTAssertTrue(output.hasSuffix("prints 'muxify abc1234 199', not 'muxify abc1234 200'"), output)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: installed)), before, shell)
            XCTAssertFalse(leftover, shell)
        }
    }

    func testAMissingVersionFileFails() throws {
        try reset()
        try FileManager.default.removeItem(atPath: "\(assets)/version")
        XCTAssertEqual(try run("/bin/sh"), "failed: cannot fetch file://\(assets)/version")
    }

    func testTheBaseURLDefaultsToTheReleaseAndTheEnvironmentOverridesIt() {
        XCTAssertEqual(HostCLI.baseURL(environment: [:]), "https://github.com/muxify-dev/muxify/releases/download/cli-latest/")
        XCTAssertEqual(HostCLI.baseURL(environment: ["MUXIFY_CLI_BASE_URL": ""]), HostCLI.defaultBaseURL)
        XCTAssertEqual(HostCLI.baseURL(environment: ["MUXIFY_CLI_BASE_URL": "http://host.orb.internal:8000/"]),
                       "http://host.orb.internal:8000/")
    }

    /// Only a Host that cannot download gets the bytes from the Mac (chain B); the script's own lines say which.
    func testOnlyTheLinesOfAHostThatCannotDownloadCallForTheMacsUpload() throws {
        try reset()
        try FileManager.default.removeItem(atPath: "\(assets)/version")
        let line = try run("/bin/sh")
        XCTAssertTrue(HostCLI.hostCannotDownload(line), line)
        XCTAssertTrue(HostCLI.hostCannotDownload("failed: neither curl nor wget"))
        XCTAssertTrue(HostCLI.hostCannotDownload("failed: cannot download file:///a/muxify-linux-x86_64"))
        for line in ["failed: no Host CLI for sunos i86pc", "skipped: app bundle /Applications/Muxify.app/Contents/Resources/bin/muxify",
                     "current abc1234 200", "failed: cannot move a to b"] {
            XCTAssertFalse(HostCLI.hostCannotDownload(line), line)
        }
        XCTAssertEqual(HostCLI.version("muxify abc1234 200").map { "\($0.sha) \($0.time)" }, "abc1234 200")
        XCTAssertNil(HostCLI.version("muxify abc1234"))
        XCTAssertNil(HostCLI.version("muxify abc1234 2x0"))
    }
}
