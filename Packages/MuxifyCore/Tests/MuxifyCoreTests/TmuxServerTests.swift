import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TmuxServerTests: DescriptorCheckedTestCase {
    private var directory: URL!
    private var other: TmuxServer!
    private var saved: [String: String?] = [:]

    override func setUpWithError() throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxs-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        other = TmuxServer(socketPath: directory.appendingPathComponent("other").path, configPath: "/dev/null")
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
    }

    override func tearDownWithError() throws {
        if let socket = try? other?.run(["display-message", "-p", "#{socket_path}"]) {
            XCTAssertEqual(socket.trimmingCharacters(in: .whitespacesAndNewlines), directory.appendingPathComponent("other").path)
            if socket.trimmingCharacters(in: .whitespacesAndNewlines) == directory.appendingPathComponent("other").path {
                _ = try? other?.run(["kill-server"])
            }
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testAServerAtASocketRunsCommandsAndGivesItsSnapshot() throws {
        try other.run(["new-session", "-d", "-s", "work", "-n", "editor", "-c", directory.path])
        XCTAssertEqual(try other.run(["display-message", "-p", "#{socket_path}"]),
                       directory.appendingPathComponent("other").path + "\n")
        let snapshot = try other.snapshot()
        XCTAssertTrue(snapshot.serverRunning)
        XCTAssertEqual(snapshot.windows.map(\.sessionName), ["work"])
        XCTAssertEqual(snapshot.windows.map(\.name), ["editor"])
    }

    func testAWindowHasAnAutomaticNameUntilSomebodyGivesItOne() throws {
        try other.run(["new-session", "-d", "-s", "work", "-c", directory.path])
        let windowID = try XCTUnwrap(try other.snapshot().windows.first?.id)
        func automatic() throws -> Bool? { try other.snapshot().windows.first?.hasAutomaticName }
        XCTAssertEqual(try automatic(), true)
        try other.run(["rename-window", "-t", windowID, "mine, too"])
        XCTAssertEqual(try automatic(), false)
        try other.run(["set-option", "-w", "-t", windowID, Tmux.automaticNameOption, "mine, too"])
        XCTAssertEqual(try automatic(), true, "Reopen marked the name")
        try other.run(["rename-window", "-t", windowID, "mine"])
        XCTAssertEqual(try automatic(), false, "a rename after Reopen")
    }

    func testAWindowKeepsTheTogglesAndMaximizeWrittenOntoIt() throws {
        try other.run(["new-session", "-d", "-s", "work", "-c", directory.path])
        let windowID = try XCTUnwrap(try other.snapshot().windows.first?.id)
        for layout in [PanelLayout(shown: .browser, maximized: .terminal), PanelLayout(shown: .both, maximized: .browser), PanelLayout()] {
            let stored = StoredBrowser(tabURLs: ["https://example.com"], layout: layout, window: windowID)
            try other.run(stored.setOptionArgs(windowID: windowID))
            XCTAssertEqual(try other.snapshot().windows.first?.storedBrowser, stored)
        }
    }

    func testAWindowKeepsTheTitlesOfItsTabsAndDropsThemWhenAnyIsBadOrTheCountDiffers() throws {
        try other.run(["new-session", "-d", "-s", "work", "-c", directory.path])
        let windowID = try XCTUnwrap(try other.snapshot().windows.first?.id)
        let long = String(repeating: "é", count: 300)
        let stored = StoredBrowser(tabURLs: ["https://a.test", "about:blank", "https://c.test"],
                                   titles: ["A \"quoted\" ; #{x}", "", long])
        try other.run(stored.setOptionArgs(windowID: windowID))
        var read = try XCTUnwrap(try other.snapshot().windows.first?.storedBrowser)
        XCTAssertEqual(read.titles, ["A \"quoted\" ; #{x}", "", String(long.prefix(200))])

        for bad in ["not json", "[1,2,3]", #"["only one"]"#, ""] {
            try other.run(["set-option", "-wq", "-t", windowID, Tmux.tabTitlesOption, bad])
            read = try XCTUnwrap(try other.snapshot().windows.first?.storedBrowser)
            XCTAssertEqual(read.tabURLs, stored.tabURLs)
            XCTAssertEqual(read.titles, [], "\(bad)")
        }

        try other.run(StoredBrowser(tabURLs: stored.tabURLs).setOptionArgs(windowID: windowID))
        XCTAssertEqual(try other.run(["show-options", "-wqv", "-t", windowID, Tmux.tabTitlesOption]), "", "no title, no option")
        try other.run(StoredBrowser(tabURLs: ["https://a.test"], titles: ["A"]).setOptionArgs(windowID: windowID))
        try other.run(StoredBrowser().setOptionArgs(windowID: windowID))
        XCTAssertEqual(try other.run(["show-options", "-wqv", "-t", windowID, Tmux.tabTitlesOption]), "", "no Tab, no option")
    }

    /// tmux stops a format that takes it more than 100 ms and drops the rest of the line, as a server that a loaded Mac
    /// holds back can. The read must not take that line's Window as gone.
    func testAReadThatTmuxCutsShortReadsAgainAndKeepsEveryWindow() throws {
        try other.run(["new-session", "-d", "-s", "work", "-n", "first", "-c", directory.path])
        try other.run(["new-window", "-d", "-t", "work", "-n", "second"])
        var reads = 0
        let snapshot = try Tmux.readSnapshot { arguments in
            let output = try self.other.run(arguments)
            reads += 1
            return reads == 1 ? Self.cutShort(output, window: "second") : output
        }
        XCTAssertEqual(snapshot.windows.map(\.name), ["first", "second"])
        XCTAssertEqual(reads, 2)
    }

    func testAReadThatTmuxCutsShortEachTimeFails() throws {
        try other.run(["new-session", "-d", "-s", "work", "-n", "first", "-c", directory.path])
        XCTAssertThrowsError(try Tmux.readSnapshot { Self.cutShort(try self.other.run($0), window: "first") }) {
            XCTAssertEqual($0 as? TmuxError, .cutShort)
        }
    }

    func testAFolderWithANewlineInItsNameIsNoCutRead() throws {
        let folder = directory.appendingPathComponent("two\nlines")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try other.run(["new-session", "-d", "-s", "work", "-n", "first", "-c", folder.path])
        XCTAssertNoThrow(try Tmux.readSnapshot(using: other.run))
    }

    /// `output` with the line of the Window named `window` stopped after its 13th field, as tmux 3.8 sent it under load.
    private static func cutShort(_ output: String, window: String) -> String {
        output.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let fields = line.components(separatedBy: Tmux.separator)
            guard fields.first == "W", fields.count > 13, fields[5] == window else { return String(line) }
            return fields.prefix(13).joined(separator: Tmux.separator) + Tmux.separator
        }.joined(separator: "\n")
    }

    func testTheLocalServerIsTheDefaultSocketEvenWhenTMUXNamesAnotherServer() throws {
        try other.run(["new-session", "-d", "-s", "elsewhere"])
        let pid = try other.run(["display-message", "-p", "#{pid}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        setenv("TMUX", directory.appendingPathComponent("other").path + "," + pid + ",0", 1)
        setenv("TMUX_PANE", "%0", 1)
        setenv("TMUX_TMPDIR", directory.path, 1)
        // No server runs on the default socket in the run directory, so tmux names that socket in its error.
        // A server that followed $TMUX would answer with the other socket instead.
        XCTAssertThrowsError(try TmuxServer.local.run(["display-message", "-p", "#{socket_path}"])) { error in
            guard case TmuxError.failed(_, let stderr) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(stderr.contains(directory.path + "/tmux-\(getuid())/default"), stderr)
        }
        XCTAssertFalse(try TmuxServer.local.snapshot().serverRunning)
    }
}
