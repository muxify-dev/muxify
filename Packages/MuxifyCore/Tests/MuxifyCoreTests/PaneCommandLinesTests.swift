import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class PaneCommandLinesTests: XCTestCase {
    private func snapshot(_ command: String, topic: String? = "topic") -> TmuxSnapshot {
        let window = TmuxWindow.fixture(sessionName: "game", name: "dev", command: command, topicID: topic)
        let pane = TmuxPane(id: "%1", windowID: "@1", command: command, agent: "", agentStatus: "", unread: false, tty: "/dev/pts/4")
        return TmuxSnapshot(windows: [window], clients: [], panes: [pane], serverRunning: true)
    }

    func testPsRunsOnlyWhenATopicPaneStartsAnotherProgram() {
        var reads = 0
        let ps = { () -> String? in
            reads += 1
            return "  41   41 pts/4    make watch\n  42   41 pts/4    sh -c build\n  43   43 pts/5    vim notes\n"
        }
        let first = PaneCommandLines().updating(for: snapshot("make"), ps: ps)
        XCTAssertEqual(first[snapshot("make").panes[0]], "make watch")
        let same = first.updating(for: snapshot("make"), ps: ps)
        XCTAssertEqual(same[snapshot("make").panes[0]], "make watch")
        XCTAssertEqual(reads, 1, "the same program is not read again")

        XCTAssertNil(same[snapshot("vim").panes[0]], "a line read for another program is stale")
        _ = same.updating(for: snapshot("vim"), ps: ps)
        XCTAssertEqual(reads, 2)

        _ = PaneCommandLines().updating(for: snapshot("zsh"), ps: ps)
        _ = PaneCommandLines().updating(for: snapshot("make", topic: nil), ps: ps)
        XCTAssertEqual(reads, 2, "a shell, or a Pane outside every Topic, needs no ps")
    }

    func testAResumeCommandHoldsOnlyWhileTheProcessThatWroteItLeadsThePane() {
        var membr = snapshot("bun")
        membr.panes[0].agent = "claude"
        membr.panes[0].resumeCommand = "membr default"
        membr.panes[0].resumePID = "41"
        let lines = PaneCommandLines().updating(for: membr) { "  41   41 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(lines.resumeCommand(of: membr.panes[0]), "membr default")
        XCTAssertEqual(lines[membr.panes[0]], "bun /home/me/.local/bin/membr", "a Pane marked as an Agent keeps its command line too")

        var nvim = membr
        nvim.panes[0] = TmuxPane(id: "%1", windowID: "@1", command: "nvim", agent: "claude", agentStatus: "", unread: false, tty: "/dev/pts/4",
                                 resumeCommand: "membr default", resumePID: "41")
        let after = lines.updating(for: nvim) { "  57   57 pts/4    nvim notes.md\n" }
        XCTAssertNil(after.resumeCommand(of: nvim.panes[0]), "the next program got the Resume Command of one that ended")
        XCTAssertEqual(after[nvim.panes[0]], "nvim notes.md")

        var restarted = membr
        restarted.panes[0].resumePID = "41"
        let again = after.updating(for: restarted) { "  63   63 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertNil(again.resumeCommand(of: restarted.panes[0]), "a pid that leads no foreground any more")

        var sameName = membr
        sameName.panes[0].resumePID = "63"
        let rewritten = lines.updating(for: sameName) { "  63   63 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(rewritten.resumeCommand(of: sameName.panes[0]), "membr default",
                       "a program that restarted under the same name and wrote its new pid")
    }

    func testAResumePIDThatPsPaddedStillMatches() {
        let row = ["P", "%1", "@1", "bun", "claude", "", "0", "", "0", "1", "/work", "membr", "/dev/pts/4", "", "", "membr default", "   41"]
        var membr = snapshot("bun")
        membr.panes = Tmux.parseSnapshot(row.joined(separator: Tmux.separator)).panes
        let lines = PaneCommandLines().updating(for: membr) { "  41   41 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(lines.resumeCommand(of: membr.panes[0]), "membr default", "`ps -o tpgid=` pads the pid with spaces")
    }
}
