import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class ViewCommandWireTests: XCTestCase {
    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testEveryViewCommandHasPinnedJSONAndRoundTrips() throws {
        let styles = PaneSearch.Styles(match: "bg=#ffff00", current: "bg=#ff8800")
        let tabID = UUID(uuidString: "00000001-0000-4000-8000-000000000000")!
        let browser = StoredBrowser(tabURLs: ["https://a.test", "about:blank"], titles: ["A", ""], activeTab: 1,
                                    layout: PanelLayout(shown: .both, maximized: .browser))
        let pinned: [(ViewCommand, String)] = [
            (.selectPane(target: "%1"), #"{"select_pane":{"target":"%1"}}"#),
            (.selectPane(target: "@2", move: .previous), #"{"select_pane":{"move":"previous","target":"@2"}}"#),
            (.selectPane(target: "%1", move: .left), #"{"select_pane":{"move":"left","target":"%1"}}"#),
            (.switchClient(client: "/dev/ttys001", target: "$1:@2"), #"{"switch_client":{"client":"/dev/ttys001","target":"$1:@2"}}"#),
            (.splitPane(target: "%1", side: .down), #"{"split_pane":{"side":"down","target":"%1"}}"#),
            (.splitPane(target: "%1", side: .left, directory: "/work"), #"{"split_pane":{"directory":"/work","side":"left","target":"%1"}}"#),
            (.splitPane(target: "%1", side: .right, full: true), #"{"split_pane":{"full":true,"side":"right","target":"%1"}}"#),
            (.resizePane(target: "%1", by: .zoom), #"{"resize_pane":{"by":{"zoom":{}},"target":"%1"}}"#),
            (.resizePane(target: "%1", by: .border(.up, cells: 10)),
             #"{"resize_pane":{"by":{"border":{"cells":10,"direction":"up"}},"target":"%1"}}"#),
            (.selectLayout(target: "%1"), #"{"select_layout":{"target":"%1"}}"#),
            (.setLastWindow(window: "@2"), #"{"set_last_window":{"window":"@2"}}"#),
            (.setAgentUnread([PaneUnread(pane: "%1", unread: true), PaneUnread(pane: "%2", unread: false)]),
             #"{"set_agent_unread":{"panes":[{"pane":"%1","unread":true},{"pane":"%2","unread":false}]}}"#),
            (.setBrowser(window: "@2", browser: browser),
             #"{"set_browser":{"browser":{"active_tab":1,"maximized":"browser","shown":"both","tabs":["https://a.test","about:blank"],"titles":["A",""]},"window":"@2"}}"#),
            (.setBrowser(window: "@2", browser: StoredBrowser()),
             #"{"set_browser":{"browser":{"active_tab":0,"shown":"terminal","tabs":[]},"window":"@2"}}"#),
            (.setBrowserView(window: "@2", view: BrowserView(activeTab: tabID, layout: PanelLayout(shown: .both, maximized: .browser)), position: 1),
             #"{"set_browser_view":{"position":1,"view":{"active_tab_id":"00000001-0000-4000-8000-000000000000","maximized":"browser","shown":"both"},"window":"@2"}}"#),
            (.setBrowserView(window: "@2", view: BrowserView(), position: nil), #"{"set_browser_view":{"view":{"shown":"terminal"},"window":"@2"}}"#),
            (.clearOpenRequests(window: "@2"), #"{"clear_open_requests":{"window":"@2"}}"#),
            (.setBrowserSocket(path: "/tmp/b.sock"), #"{"set_browser_socket":{"path":"/tmp/b.sock"}}"#),
            (.setBrowserSocket(path: nil), #"{"set_browser_socket":{}}"#),
            (.activePane(window: "@2"), #"{"active_pane":{"window":"@2"}}"#),
            (.paneIsActive(pane: "%1"), #"{"pane_is_active":{"pane":"%1"}}"#),
            (.findInPane(.query, query: "error", target: "@2", styles: styles),
             #"{"find_in_pane":{"query":"error","step":"query","styles":{"current":"bg=#ff8800","match":"bg=#ffff00"},"target":"@2"}}"#),
            (.cancelFind(pane: "%1"), #"{"cancel_find":{"pane":"%1"}}"#),
            (.capturePane(pane: "%1", fromLine: -3), #"{"capture_pane":{"from_line":-3,"pane":"%1"}}"#),
            (.sendKeys(target: "%1", keys: ["ls"], literal: true, client: "/dev/ttys001"),
             #"{"send_keys":{"client":"/dev/ttys001","keys":["ls"],"literal":true,"target":"%1"}}"#),
            (.sendKeys(target: "%1", keys: ["Enter"], literal: false, client: nil),
             #"{"send_keys":{"keys":["Enter"],"literal":false,"target":"%1"}}"#),
            (.newWindow(target: "$1:@2", after: true, directory: "/work", command: "vi a"),
             #"{"new_window":{"after":true,"command":"vi a","directory":"/work","target":"$1:@2"}}"#),
            (.killSession(session: "$9"), #"{"kill_session":{"session":"$9"}}"#),
            (.clientPane(client: "/dev/ttys001"), #"{"client_pane":{"client":"/dev/ttys001"}}"#),
            (.paste(pane: "%1", text: "/tmp/a b"), #"{"paste":{"pane":"%1","text":"/tmp/a b"}}"#),
            (.startPending(pane: "%1", command: "claude --resume 'a'", agent: .claude),
             #"{"start_pending":{"agent":"claude","command":"claude --resume 'a'","pane":"%1"}}"#),
            (.startPending(pane: "%1", command: "membr default", agent: nil), #"{"start_pending":{"command":"membr default","pane":"%1"}}"#),
        ]
        for (command, text) in pinned {
            XCTAssertEqual(try json(command), text)
            XCTAssertEqual(try JSONDecoder().decode(ViewCommand.self, from: Data(text.utf8)), command, text)
        }
    }

    func testEachCommandIsOneTmuxInvocationAsTheAppSentItBefore() {
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .selectPane(target: "@2", move: .next)), ["select-pane", "-t", "@2.+"])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .selectPane(target: "%1", move: .up)), ["select-pane", "-U", "-t", "%1"])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .switchClient(client: "/dev/t", target: "$1:@2")),
                       ["switch-client", "-Z", "-c", "/dev/t", "-t", "$1:@2"])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .splitPane(target: "%1", side: .up)),
                       ["split-window", "-v", "-b", "-t", "%1", "-c", Tmux.paneFolder])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .splitPane(target: "%1", side: .down, full: true)),
                       ["split-window", "-v", "-f", "-t", "%1", "-c", Tmux.paneFolder])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .splitPane(target: "%1", side: .right, full: true)),
                       ["split-window", "-h", "-f", "-t", "%1", "-c", Tmux.paneFolder])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .splitPane(target: "%1", side: .right, full: false)),
                       ["split-window", "-h", "-t", "%1", "-c", Tmux.paneFolder])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .resizePane(target: "%1", by: .border(.left, cells: 10))),
                       ["resize-pane", "-L", "-t", "%1", "10"])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .setAgentUnread([PaneUnread(pane: "%1", unread: true), PaneUnread(pane: "%2", unread: false)])),
                       AgentUnread.command(true, paneID: "%1") + [";"] + AgentUnread.command(false, paneID: "%2"))
        let browser = StoredBrowser(tabURLs: ["https://a.test"])
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .setBrowser(window: "@2", browser: browser)), browser.setOptionArgs(windowID: "@2"))
        let view = ViewCommandExecutor.arguments(for: .setBrowserView(window: "@2", view: BrowserView(activeTab: browser.tabs.tabs[0].id), position: 0))
        XCTAssertEqual(view.prefix(6), ["set-option", "-wq", "-t", "@2", Tmux.activeTabOption, "0"])
        XCTAssertFalse(view.contains(Tmux.tabsOption), "only edits change the Tabs")
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .newWindow(target: "$1:", after: false, directory: "/h", command: "vi")),
                       ["new-window", "-d", "-P", "-F", "#{window_id}", "-t", "$1:", "-c", "/h", "vi"])
        let typing = ["send-keys", "-c", "", "-t", "%1", "Enter"]
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .startPending(pane: "%1", command: "membr default", agent: nil)),
                       ["set-option", "-pqu", "-t", "%1", Tmux.pendingStartOption, ";",
                        "send-keys", "-c", "", "-l", "-t", "%1", "--", "membr default", ";"] + typing,
                       "the option goes in the same tmux command that types it, so the command runs once")
        XCTAssertEqual(ViewCommandExecutor.arguments(for: .startPending(pane: "%1", command: "claude --resume 'a'", agent: .claude),
                                                     now: Date(timeIntervalSince1970: 1_800_000_000)),
                       ["set-option", "-pqu", "-t", "%1", Tmux.pendingStartOption, ";",
                        "set-option", "-p", "-t", "%1", Tmux.agentStartingOption, "claude 1800000000", ";",
                        "send-keys", "-c", "", "-l", "-t", "%1", "--", "claude --resume 'a'", ";"] + typing,
                       "an Agent's start is recorded at the time of the typing, before the keys")
    }
}

final class ViewCommandExecutorTests: DescriptorCheckedTestCase {
    private var directory: URL!
    private var server: TmuxServer!
    private var socket: String { directory.appendingPathComponent("view").path }
    private var executor: ViewCommandExecutor { ViewCommandExecutor(server: server) }
    private var clientProcess: Process?
    private var saved: [String: String?] = [:]

    override func setUpWithError() throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxv-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = TmuxServer(socketPath: socket, configPath: "/dev/null")
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
        try server.run(["new-session", "-d", "-s", "work", "-x", "120", "-y", "40", "-c", directory.path])
    }

    override func tearDownWithError() throws {
        if let clientProcess, clientProcess.isRunning { clientProcess.terminate(); clientProcess.waitUntilExit() }
        // The Client's input is open until closed: on Linux a Process and its Pipes are never freed (DescriptorCheck).
        try? (clientProcess?.standardInput as? Pipe)?.fileHandleForWriting.close()
        clientProcess = nil
        if let found = try? server?.run(["display-message", "-p", "#{socket_path}"]).trimmingCharacters(in: .whitespacesAndNewlines),
           found == socket {
            _ = try? server?.run(["kill-server"])
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func tmux(_ arguments: [String]) throws -> String {
        try server.run(arguments).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A Client attached to `session` in a pseudo-terminal: its tty and pid.
    private func attachClient(to session: String) throws -> ViewCommandExecutor.Client {
        let binary = try XCTUnwrap(server.binary)
        let attach = [binary, "-u", "-S", socket, "-f", "/dev/null", "attach-session", "-t", session]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        #if os(Linux)
        process.arguments = ["-qfc", attach.map(Tmux.shellQuote).joined(separator: " "), "/dev/null"]
        #else
        process.arguments = ["-q", "/dev/null"] + attach
        #endif
        var environment = ProcessInfo.processInfo.environment
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        clientProcess = process
        var fields: [String] = []
        guard eventually("no attached Client", until: {
            fields = (try? tmux(["list-clients", "-F", "#{client_tty} #{client_pid}"]))?.components(separatedBy: " ") ?? []
            return fields.count == 2 && !fields[0].isEmpty
        }) else { throw TmuxError.timedOut }
        return ViewCommandExecutor.Client(tty: fields[0], pid: try XCTUnwrap(Int(fields[1])))
    }

    /// A control Client, as native Panes attach, has no tty: its name stands for one.
    func testASwitchMovesAControlClientThatItNamesAsItsOwn() throws {
        try server.run(["new-session", "-d", "-s", "other"])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: try XCTUnwrap(server.binary))
        process.arguments = ["-S", socket, "-f", "/dev/null", "-C", "attach-session", "-t", "work"]
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        clientProcess = process
        var name = ""
        XCTAssertTrue(eventually("no control Client", until: {
            name = (try? tmux(["list-clients", "-F", "#{client_name}"])) ?? ""
            return !name.isEmpty
        }))
        let client = ViewCommandExecutor.Client(tty: name, pid: Int(process.processIdentifier))

        try ViewCommandExecutor(server: server, ownClient: client).run(.switchClient(client: name, target: "=other:"))

        XCTAssertEqual(try tmux(["list-clients", "-F", "#{session_name}"]), "other")
    }

    func testStartPendingClearsTheOptionAndTypesTheCommandWithEnter() throws {
        let pane = try tmux(["new-window", "-P", "-F", "#{pane_id}", "-t", "=work:", "exec cat"])
        try server.run(["set-option", "-p", "-t", pane, Tmux.pendingStartOption, "echo started"])
        let before = Int(Date().timeIntervalSince1970)
        try executor.run(.startPending(pane: pane, command: "echo started", agent: .claude))
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", pane, "#{\(Tmux.pendingStartOption)}"]), "")
        let recorded = try XCTUnwrap(AgentStart(option: try tmux(["display-message", "-p", "-t", pane, "#{\(Tmux.agentStartingOption)}"])))
        XCTAssertEqual(recorded.kind, .claude)
        XCTAssertGreaterThanOrEqual(recorded.since, before, "the start counts from the typing, not from the Reopen")
        XCTAssertTrue(eventually("cat never got the line", until: {
            (try? tmux(["capture-pane", "-p", "-t", pane]))?.components(separatedBy: "\n").filter { $0 == "echo started" }.count == 2
        }), "cat echoes the typed line after Enter, so the line shows twice")
    }

    func testSplitPaneAndSelectPane() throws {
        let first = try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        try executor.run(.splitPane(target: first, side: .right))
        let panes = try tmux(["list-panes", "-t", "=work:", "-F", "#{pane_id}"]).components(separatedBy: "\n")
        XCTAssertEqual(panes.count, 2)
        let second = try XCTUnwrap(panes.first { $0 != first })
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"]), second, "the new Pane is active")
        XCTAssertEqual(try executor.run(.activePane(window: "=work:")).components(separatedBy: " ").first, second)

        try executor.run(.selectPane(target: first))
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"]), first)
        XCTAssertEqual(try executor.run(.paneIsActive(pane: first)).trimmingCharacters(in: .whitespacesAndNewlines), "1")
        try executor.run(.selectPane(target: first, move: .right))
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"]), second)
    }

    func testZoomPaneZoomsTheCurrentPaneAndASecondShowsAllThePanesAgain() throws {
        let first = try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        try server.run(["split-window", "-d", "-t", first])
        try executor.run(.resizePane(target: first, by: .zoom))
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{window_zoomed_flag}"]), "1")
        try executor.run(.resizePane(target: first, by: .zoom))
        XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{window_zoomed_flag}"]), "0")
    }

    func testEachSplitPutsTheNewPaneOnItsSideInTheCurrentPanesFolder() throws {
        func fields(_ target: String, _ format: String) throws -> [Int] {
            try tmux(["display-message", "-p", "-t", target, format]).split(separator: " ").compactMap { Int($0) }
        }
        // The new Pane runs the default command, here a plain sleep, so that no shell config changes its folder.
        try server.run(["set-option", "-g", "default-shell", "/bin/sh", ";", "set-option", "-g", "default-command", "exec sleep 600"])
        let sides: [(PaneDirection, Bool)] = [(.left, false), (.up, false), (.down, true), (.right, true)]
        for (side, full) in sides {
            let name = "split-\(side)-\(full)"
            let folder = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // tmux reads the new Pane's #{pane_current_path} in the Session's current Window, as the shown Window is.
            let current = try tmux(["new-window", "-P", "-F", "#{pane_id}", "-t", "=work:", "-n", name, "-c", folder.path,
                                    "exec sleep 600"])
            // A full split spans the Window's edge: a Pane beside the current one makes a normal split shorter than it.
            if full { try server.run(["split-window", "-d", side == .down ? "-h" : "-v", "-t", current, "exec sleep 600"]) }
            let path = try tmux(["display-message", "-p", "-t", current, "#{pane_current_path}"])
            XCTAssertTrue(path.hasSuffix("/" + name), path)

            try executor.run(.splitPane(target: current, side: side, full: full ? true : nil))
            let new = try tmux(["display-message", "-p", "-t", "=work:\(name)", "#{pane_id}"])
            XCTAssertNotEqual(new, current, "\(name) made no new active Pane")
            let corner = try fields(current, "#{pane_left} #{pane_top}")
            let (left, top) = (corner[0], corner[1])
            let pane = try fields(new, "#{pane_left} #{pane_top} #{pane_width} #{pane_height}")
            let window = try fields(new, "#{window_width} #{window_height}")
            switch side {
            case .left: XCTAssertTrue(pane[0] < left && pane[1] == top, "\(name): \(pane) is not left of \(left),\(top)")
            case .up: XCTAssertTrue(pane[1] < top && pane[0] == left, "\(name): \(pane) is not above \(left),\(top)")
            case .down: XCTAssertTrue(pane[0] == 0 && pane[2] == window[0] && pane[1] + pane[3] == window[1],
                                      "\(name): \(pane) does not span the bottom of the \(window) Window")
            case .right: XCTAssertTrue(pane[1] == 0 && pane[3] == window[1] && pane[0] + pane[2] == window[0],
                                       "\(name): \(pane) does not span the right of the \(window) Window")
            }
            eventually("\(name): the new Pane did not start in \(path)") {
                (try? self.tmux(["display-message", "-p", "-t", new, "#{pane_current_path}"])) == path
            }
        }
    }

    func testSelectPaneMakesThePaneInEachDirectionAndInTmuxOrderActive() throws {
        // A cross of five Panes: the current one in the middle, one Pane on each side of it.
        let top = try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        let middle = try tmux(["split-window", "-v", "-P", "-F", "#{pane_id}", "-t", top])
        let bottom = try tmux(["split-window", "-v", "-P", "-F", "#{pane_id}", "-t", middle])
        let left = try tmux(["split-window", "-h", "-b", "-P", "-F", "#{pane_id}", "-t", middle])
        let right = try tmux(["split-window", "-h", "-P", "-F", "#{pane_id}", "-t", middle])
        let order = try tmux(["list-panes", "-t", "=work:", "-F", "#{pane_id}"]).components(separatedBy: "\n")
        let index = try XCTUnwrap(order.firstIndex(of: middle))
        let window = try tmux(["display-message", "-p", "-t", "=work:", "#{window_id}"])
        let expected: [(PaneMove, String, String)] = [
            (.left, middle, left), (.right, middle, right), (.up, middle, top), (.down, middle, bottom),
            (.previous, window, order[(index - 1 + order.count) % order.count]), (.next, window, order[(index + 1) % order.count]),
        ]
        for (move, target, pane) in expected {
            try server.run(["select-pane", "-t", middle])
            try executor.run(.selectPane(target: target, move: move))
            XCTAssertEqual(try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"]), pane, "\(move)")
        }
    }

    func testSetAgentUnreadSetsAndClearsEachPane() throws {
        let first = try tmux(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        let second = try tmux(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", first])
        func unread(_ pane: String) throws -> String { try tmux(["show-options", "-pqv", "-t", pane, Tmux.agentUnreadOption]) }
        try executor.run(.setAgentUnread([PaneUnread(pane: first, unread: true), PaneUnread(pane: second, unread: true)]))
        XCTAssertEqual(try unread(first), "1")
        XCTAssertEqual(try unread(second), "1")
        try executor.run(.setAgentUnread([PaneUnread(pane: first, unread: false)]))
        XCTAssertEqual(try unread(first), "")
        XCTAssertEqual(try unread(second), "1")
    }

    func testCapturePaneReadsThePaneFromALine() throws {
        let pane = try tmux(["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=work:", "printf 'first-line\\nsecond-line\\n'; exec sleep 60"])
        eventually("the Pane's output did not come") { (try? executor.run(.capturePane(pane: pane, fromLine: 0)))?.contains("second-line") == true }
        let text = try executor.run(.capturePane(pane: pane, fromLine: 1))
        XCTAssertTrue(text.hasPrefix("second-line"), text)
        XCTAssertFalse(text.contains("first-line"), text)
    }

    func testAPasteLongerThanATmuxCommandLineArrivesWholeWithItsLineBreaks() throws {
        // The terminal passes each byte on as it comes: no line editing, and a carriage return stays one.
        let out = directory.appendingPathComponent("pasted")
        let pane = try tmux(["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=work:",
                             "stty -icanon -icrnl -echo; exec cat > \(Tmux.shellQuote(out.path))"])
        eventually("cat did not start") { (try? self.tmux(["display-message", "-p", "-t", pane, "#{pane_current_command}"])) == "cat" }
        let text = "first line\nsecond é line\n" + String(repeating: "0123456789", count: 2000) + "\nlast"
        try executor.run(.paste(pane: pane, text: text))
        eventually("the paste did not arrive whole") { (try? String(contentsOf: out, encoding: .utf8)) == text }
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), text)
        XCTAssertEqual(try tmux(["list-buffers", "-F", "#{buffer_name}"]), "", "the paste left its buffer")
    }

    /// Pastes `text` into a new Pane that writes what it gets to a file, and returns the file's text once `expected` bytes came.
    private func pasted(_ text: String, expecting expected: Int? = nil) throws -> String {
        let out = directory.appendingPathComponent("pasted-\(UUID().uuidString)")
        let pane = try tmux(["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=work:",
                             "stty -icanon -icrnl -echo; exec cat > \(Tmux.shellQuote(out.path))"])
        eventually("cat did not start") { (try? self.tmux(["display-message", "-p", "-t", pane, "#{pane_current_command}"])) == "cat" }
        try executor.run(.paste(pane: pane, text: text))
        let bytes = expected ?? text.utf8.count
        eventually("the paste did not arrive") { ((try? Data(contentsOf: out))?.count ?? 0) >= bytes }
        return try String(contentsOf: out, encoding: .utf8)
    }

    func testAPasteKeepsEachSemicolonThatEndsAPartOrTheText() throws {
        // tmux takes an argument that ends in `;` as the end of a command, and one that ends in `\;` as a `;`.
        let part = String(repeating: "x", count: ViewCommandExecutor.pastePart - 1)
        for text in ["echo hi;", "a\\;", "end;;", ";", "a\\\\;", (part + ";") + (part + "\\;") + (part + ";;") + "end;"] {
            let got = try pasted(text)
            XCTAssertTrue(got == text, "\(text.suffix(12).debugDescription) arrived as \(got.suffix(12).debugDescription), \(got.count) of \(text.count) characters")
        }
    }

    func testAPasteDropsControlCharactersButTabAndLineBreaks() throws {
        // `ESC[201~` could end a bracketed paste early, a ^C could stop the Agent, and a NUL cannot go in a command line.
        let text = "keep\ttab\r\nline\u{1B}[201~after\u{03}\u{07}\u{00}\u{7F}end"
        let kept = "keep\ttab\r\nline[201~afterend"
        let got = try pasted(text, expecting: kept.utf8.count)
        XCTAssertEqual(Array(got.utf8), Array(kept.utf8))
    }

    func testSwitchClientMovesTheOwnClient() throws {
        try server.run(["new-session", "-d", "-s", "other", "-c", directory.path])
        let client = try attachClient(to: "work")
        let own = ViewCommandExecutor(server: server, ownClient: client)
        try own.run(.switchClient(client: client.tty, target: "=other:"))
        XCTAssertEqual(try tmux(["list-clients", "-F", "#{client_session}"]), "other")
        XCTAssertTrue(try own.run(.clientPane(client: client.tty)).hasPrefix("%"))
    }

    func testASwitchRunsOnTheListenerWhenOneTakesItAndHereWhenNone() throws {
        var ran: [[String]] = []
        var listener: [String] = []
        var attached = true
        let executor = ViewCommandExecutor(run: { ran.append($0); return "" }, switchOnListener: { client, target in
            if attached { listener.append(client + " " + target) }
            return attached
        })
        try executor.run(.switchClient(client: "/dev/ttys001", target: "$1:@2"))
        XCTAssertEqual(listener, ["/dev/ttys001 $1:@2"])
        XCTAssertEqual(ran, [], "a switch that the Listener took also ran here")

        attached = false
        try executor.run(.switchClient(client: "/dev/ttys001", target: "$1:@2"))
        XCTAssertEqual(ran, [["switch-client", "-Z", "-c", "/dev/ttys001", "-t", "$1:@2"]])
        try executor.run(.selectPane(target: "%1", move: nil))
        XCTAssertEqual(ran.last, ["select-pane", "-t", "%1"], "only a switch goes to the Listener")
    }

    func testTheOwnClientCheckRefusesACommandWhoseTTYNamesAnotherClient() throws {
        try server.run(["new-session", "-d", "-s", "other", "-c", directory.path])
        let client = try attachClient(to: "work")
        // The tty now belongs to a Client of another pid, as after the App Window's Client ended.
        let changed = ViewCommandExecutor(server: server, ownClient: .init(tty: client.tty, pid: client.pid + 100_000))
        XCTAssertThrowsError(try changed.run(.switchClient(client: client.tty, target: "=other:"))) { error in
            XCTAssertEqual(error as? ViewCommandError, .clientChanged(tty: client.tty))
        }
        XCTAssertThrowsError(try changed.run(.clientPane(client: client.tty)))
        XCTAssertEqual(try tmux(["list-clients", "-F", "#{client_session}"]), "work", "the refused switch did not run")
        let gone = ViewCommandExecutor(server: server, ownClient: client)
        XCTAssertThrowsError(try gone.run(.switchClient(client: "/dev/ttys-none", target: "=other:")),
                             "a tty that names no Client is refused")
    }
}
