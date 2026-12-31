import AppKit
import WebKit
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

final class ConfigTests: XCTestCase {
    private let root = "/cfg/muxify/config.yaml"

    private func load(_ files: [String: String]) throws -> Config {
        try Config.load(path: root, fontFamilies: { ["Test Sans", "Test Mono"] }) { files[$0] }.get()
    }

    private func load(_ text: String) throws -> Config {
        try load([root: text])
    }

    private func trigger(_ string: String) -> KeyTrigger {
        try! KeyTrigger(string)
    }

    /// `chat_view.enabled` is the older name of `chat_view.open_agents`.
    func testTheOlderChatViewEnabledKeyReadsAsOpenAgentsWithNoProblem() throws {
        let config = try load("chat_view:\n  enabled: true")
        XCTAssertTrue(config.chatView.opensAgents)
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(try load("chat_view:\n  enabled: 1").problems.map(\.message), ["chat_view.enabled: expected a boolean"])
    }

    /// One row for each boolean key: its default, the other value, a value that is not a boolean, an unknown key beside
    /// it, its section that is not a mapping, and whether a remote Config cannot set it.
    func testEachBooleanKeyTakesOnlyABooleanAndKeepsItsDefault() throws {
        let keys: [(path: [String], value: KeyPath<Config, Bool>, byDefault: Bool, remoteCannotSetIt: Bool)] = [
            (["notifications", "manual_read"], \.notifications.manualRead, false, false),
            (["browser", "vim_keys"], \.browser.vimKeys, true, true),
            (["browser", "history"], \.browser.history, true, true),
            (["diagnostics", "enabled"], \.diagnostics.enabled, false, true),
            (["diagnostics", "display_links"], \.diagnostics.displayLinks, false, true),
            (["diagnostics", "record_panes"], \.diagnostics.recordPanes, false, true),
            (["chat_view", "open_agents"], \.chatView.opensAgents, false, true),
            (["ui", "focus_marker"], \.focusMarker, false, false),
            (["ui", "native_panes"], \.nativePanes, true, false),
            (["ui", "pane_controls"], \.paneControls, true, false),
            (["ui", "pulse"], \.pulse, true, false),
            (["topics", "reopen_at_launch"], \.topics.reopenAtLaunch, false, false),
            (["worktrees", "recreate_on_reopen"], \.topics.recreateWorktreesOnReopen, true, false),
            (["sidebar", "titles", "wrap"], \.sidebar.wrapsTitles, true, false),
        ]
        /// `keys` as nested mappings that end in `text`, with `sibling` beside the last key.
        func yaml(_ keys: [String], _ text: String, then sibling: String = "") -> String {
            let lines = keys.enumerated().map { String(repeating: "  ", count: $0) + $1 + ":" }
            return lines.joined(separator: "\n") + " " + text
                + (sibling.isEmpty ? "" : "\n" + String(repeating: "  ", count: keys.count - 1) + sibling)
        }
        for (path, value, byDefault, remoteCannotSetIt) in keys {
            let name = path.joined(separator: "."), parent = path.dropLast().joined(separator: ".")
            XCTAssertEqual(try load("")[keyPath: value], byDefault, name)
            let set = try load(yaml(path, "\(!byDefault)"))
            XCTAssertEqual(set[keyPath: value], !byDefault, name)
            XCTAssertEqual(set.problems, [], name)
            for bad in ["yes please", "1", "'\(!byDefault)'", "\"\(!byDefault)\"", "[true]"] {
                let config = try load(yaml(path, bad, then: "zz: 1"))
                XCTAssertEqual(config[keyPath: value], byDefault, "\(name): \(bad)")
                XCTAssertEqual(config.problems, [
                    ConfigProblem(path: root, line: path.count, message: "\(name): expected a boolean"),
                    ConfigProblem(path: root, line: path.count + 1, message: "unknown key \"\(parent).zz\""),
                ], "\(name): \(bad)")
            }
            XCTAssertEqual(try load(yaml(Array(path.dropLast()), "false")).problems.map(\.message),
                           ["\(parent): expected a mapping"], name)
            let remote = try Config.load(path: root, isRemote: true) { _ in yaml(path, "\(!byDefault)") }.get()
            XCTAssertEqual(remote[keyPath: value], remoteCannotSetIt ? byDefault : !byDefault, "\(name) in a remote Config")
            XCTAssertEqual(remote.problems, [], "\(name) in a remote Config")
        }
    }

    func testANamedAgentTakesAName() throws {
        let config = try load("agents:\n  membr:\n    name: Membr\n  other:\n    name: Other")
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.agents, ["membr": .init(name: "Membr"), "other": .init(name: "Other")])
        XCTAssertEqual(config.displayName(of: .named("membr")), "Membr")
        XCTAssertEqual(config.displayName(of: .named("unlisted")), "unlisted")
        XCTAssertEqual(config.displayName(of: .claude), "Claude Code")
    }

    func testTheAgentsSectionReportsEachMistakeAndKeepsTheRest() throws {
        let cases: [(text: String, message: String)] = [
            ("agents:\n  bad name:\n    name: x", "agents.bad name: a name is 1 to 32 letters, digits, _ or -"),
            ("agents:\n  membr:\n    colour: red", "unknown key \"agents.membr.colour\""),
            ("agents:\n  membr:\n    adapter: [membr, adapter]", "unknown key \"agents.membr.adapter\""),
            ("agents:\n  membr:\n    name: [a]", "agents.membr.name: expected a name"),
            ("agents: membr", "agents: expected a mapping"),
        ]
        for (text, message) in cases {
            let config = try load(text)
            XCTAssertEqual(config.problems.map(\.message), [message], text)
            XCTAssertNil(config.agents.values.compactMap(\.name).first, text)
        }
        XCTAssertEqual(try load("agents:\n  claude:\n    name: Claude").agents["claude"]?.name, "Claude")
    }

    func testARemoteConfigAndAHostReadTheAgentsSection() throws {
        let remote = try Config.load(path: root, isRemote: true, fontFamilies: { [] }) { [root] in $0 == root ? "agents:\n  membr:\n    name: Membr" : nil }.get()
        XCTAssertEqual(remote.displayName(of: .named("membr")), "Membr")
        XCTAssertEqual(remote.problems, [])
    }

    func testBackgroundUpdateChecksAreOnByDefaultOnTheBuildsOwnChannel() throws {
        XCTAssertEqual(try load("").update, Config.Update(check: true, channel: nil))
        let set = try load("update:\n  check: false\n  channel: tip")
        XCTAssertEqual(set.update, Config.Update(check: false, channel: .tip))
        XCTAssertTrue(set.problems.isEmpty)
        XCTAssertEqual(try load("update:\n  channel: stable").update, Config.Update(channel: .stable))
    }

    func testABadUpdateValueIsAProblemAndKeepsTheDefault() throws {
        let invalid = try load("update:\n  check: yes please\n  channel: beta\n  interval: 12")
        XCTAssertEqual(invalid.update, Config.Update())
        XCTAssertEqual(invalid.problems.map(\.message), ["update.check: expected a boolean", "update.channel: expected stable or tip",
                                                         "unknown key \"update.interval\""])
        for value in ["1", "[tip]", "true", "Tip"] {
            let wrong = try load("update:\n  channel: \(value)")
            XCTAssertNil(wrong.update.channel, value)
            XCTAssertEqual(wrong.problems.map(\.message), ["update.channel: expected stable or tip"], value)
        }
        XCTAssertEqual(try load("update: true").problems.count, 1)
    }

    func testARemoteConfigsUpdateSectionIsIgnoredWithoutAProblem() throws {
        let remote = try Config.load(path: root, isRemote: true) { _ in "update:\n  check: false\n  channel: tip\n  bad: 1" }.get()
        XCTAssertEqual(remote.update, Config.Update())
        XCTAssertTrue(remote.problems.isEmpty)
    }

    func testMuxifyConfigChoosesTheConfigFileElseTheXDGPath() {
        func path(_ environment: [String: String]) -> String { MuxifyPaths(environment: environment, home: "/Users/me").configFile.path }
        XCTAssertEqual(path([:]), "/Users/me/.config/muxify/config.yaml")
        XCTAssertEqual(path(["XDG_CONFIG_HOME": "/xdg"]), "/xdg/muxify/config.yaml")
        XCTAssertEqual(path(["XDG_CONFIG_HOME": "/xdg", "MUXIFY_CONFIG": "/tmp/testing.yaml"]), "/tmp/testing.yaml")
        XCTAssertEqual(path(["MUXIFY_CONFIG": "~/personal.yaml"]), "/Users/me/personal.yaml")
        XCTAssertEqual(path(["XDG_CONFIG_HOME": "/xdg", "MUXIFY_CONFIG": ""]), "/xdg/muxify/config.yaml", "an empty value is unset")
        XCTAssertEqual(path(["XDG_CONFIG_HOME": ""]), "/Users/me/.config/muxify/config.yaml", "an empty value is unset")
    }

    func testAnOldOpenSwitcherIsAProblemThatNamesGoTo() throws {
        let old = try load("keybindings:\n  open_switcher: cmd+p")
        XCTAssertEqual(old.problems.map(\.message),
                       ["open_switcher is gone: the Go to… Command Palette replaces the Switcher; bind it in command_palettes"])
    }

    func testARemovedKeybindingNameIsAProblemThatNamesItsReplacement() throws {
        let config = try load("keybindings:\n  move_session_to_topic: cmd+e\n  move_pane: cmd+shift+t")
        XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2, message: "move_session_to_topic is gone: use move_session")])
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+e"), focus: nil), "a removed name still binds its trigger")
        XCTAssertEqual(config.keybinds.firstTrigger(for: .moveSession), trigger("cmd+shift+m"))
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+shift+t"), focus: .terminal), .movePane)
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+shift+t"), focus: .browser), .reopenClosedTab,
                       "restating Move Pane's default took the key from Reopen Closed Tab")
    }

    func testARemovedPaletteNameIsAProblemEvenWhereTheGlobalScopeUsesIt() throws {
        let config = try load("""
        keybindings:
          move_window: ctrl+cmd+w
          command_palette:
            move_window: alt+9
        """)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 4, message: "move_window is gone: use choose_window"),
        ])
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+cmd+w"), focus: nil), .moveWindow)
        XCTAssertNil(config.paletteKeybinds.action(for: trigger("alt+9")))
        XCTAssertEqual(config.paletteKeybinds.firstTrigger(for: .chooseWindow), trigger("alt+2"))
    }

    func testLayoutAndFocusDefaults() throws {
        let config = try load("")
        let expected: [(ConfigAction, [String])] = [
            (.toggleMaximize, ["shift+cmd+enter"]),
            (.toggleMaximizeTerminal, ["alt+cmd+j"]),
            (.toggleMaximizeBrowser, ["alt+cmd+b"]),
            (.focusTerminal, ["cmd+shift+j", "ctrl+backquote", "ctrl+0", "alt+0"]),
            (.focusBrowser, ["cmd+shift+b"]),
            (.toggleFocus, ["cmd+0"]),
            (.movePane, ["cmd+shift+t"]),
            (.reopenClosedTab, ["cmd+shift+t"]),
            (.moveWindow, []),
            (.moveSession, ["cmd+shift+m"]),
            (.toggleTerminal, ["cmd+j"]),
            (.toggleBrowser, ["cmd+b"]),
        ]
        for (action, spellings) in expected {
            XCTAssertEqual(config.keybinds.triggers[action] ?? [], spellings.map(trigger), action.rawValue)
        }
        XCTAssertEqual(config.keybinds.action(for: trigger("alt+cmd+t"), focus: nil), .toggleSidebarMode,
                       "the old Maximize Terminal default now switches the Sidebar mode")
        XCTAssertEqual(config.problems, [])
    }

    func testCloseTabTakesCommandWOnlyWhileTheBrowserHasFocus() throws {
        let config = try load("")
        let key = trigger("cmd+w")
        XCTAssertEqual(ConfigAction.closeTab.requiredFocus, .browser)
        XCTAssertEqual(config.keybinds.firstTrigger(for: .closeTab), key)
        XCTAssertEqual(config.keybinds.action(for: key, focus: .browser), .closeTab)
        XCTAssertNil(config.keybinds.action(for: key, focus: .terminal), "⌘W did not go on to Ghostty from the Terminal")
        XCTAssertNil(config.keybinds.action(for: key, focus: nil))
        let shared = try load("keybindings:\n  close_tab: cmd+shift+w\n  move_window: cmd+shift+w")
        XCTAssertEqual(shared.problems, [])
        XCTAssertEqual(shared.keybinds.action(for: trigger("cmd+shift+w"), focus: .browser), .closeTab)
        XCTAssertEqual(shared.keybinds.action(for: trigger("cmd+shift+w"), focus: .terminal), .moveWindow)
        XCTAssertNil(shared.keybinds.action(for: key, focus: .browser), "a new key for close_tab kept ⌘W")
    }

    func testReopenClosedTabSharesMovePanesKeyAndWinsWhileTheBrowserHasFocus() throws {
        let key = trigger("cmd+shift+t")
        XCTAssertEqual(ConfigAction.reopenClosedTab.requiredFocus, .browser)
        for (name, config) in [("defaults", try load("")), ("restated", try load("keybindings:\n  reopen_closed_tab: cmd+shift+t"))] {
            XCTAssertEqual(config.keybinds.action(for: key, focus: .browser), .reopenClosedTab, name)
            XCTAssertEqual(config.keybinds.action(for: key, focus: .terminal), .movePane, name)
            XCTAssertEqual(config.keybinds.action(for: key, focus: nil), .movePane, name)
            XCTAssertEqual(config.problems, [], name)
        }
        let both = try load("keybindings:\n  move_pane: alt+t\n  reopen_closed_tab: alt+t\n  browser_back: alt+t")
        XCTAssertEqual(both.keybinds.action(for: trigger("alt+t"), focus: .browser), .reopenClosedTab)
        XCTAssertEqual(both.keybinds.action(for: trigger("alt+t"), focus: .terminal), .movePane)
        XCTAssertEqual(both.problems, [ConfigProblem(path: root, line: 4, message: "alt+t is already bound to reopen_closed_tab")])
        let claimed = try load("keybindings:\n  new_topic: cmd+shift+t")
        for focus in [KeyFocus.terminal, .browser, .chatView, nil] {
            XCTAssertEqual(claimed.keybinds.action(for: key, focus: focus), .newTopic, "\(String(describing: focus))")
        }
        XCTAssertNil(claimed.keybinds.firstTrigger(for: .movePane))
        XCTAssertNil(claimed.keybinds.firstTrigger(for: .reopenClosedTab))
        XCTAssertEqual(claimed.problems, [])
        let palette = try load("""
        keybindings:
          reopen_closed_tab: cmd+p
        command_palettes:
          - name: Sessions
            keybinding: cmd+p
            sources: [sessions]
        """)
        XCTAssertEqual(palette.problems, [ConfigProblem(path: root, line: 5, message: "cmd+p is already bound to reopen_closed_tab")])
        XCTAssertEqual(palette.commandPalettes.first?.triggers, [])
    }

    func testSidebarViewsDefaultToTrueAndAcceptBooleans() throws {
        XCTAssertEqual(try load("").sidebar, Config.Sidebar(board: true, sessions: true))
        XCTAssertEqual(try load("").sidebar.agents, .init(nil), "the View menu decides")
        XCTAssertNil(try load("").sidebar.panes, "the View menu decides")
        XCTAssertTrue(try load("").sidebar.animateSwitching)
        let config = try load("sidebar:\n  board: false\n  sessions: true\n  animate_switching: false\n  agents: false\n  panes: true")
        XCTAssertEqual(config.sidebar, Config.Sidebar(board: false, sessions: true, animateSwitching: false, agents: .init(false), panes: true))
        XCTAssertTrue(try load("sidebar:\n  animate_switching: true").sidebar.animateSwitching)
        XCTAssertTrue(config.problems.isEmpty)
    }

    func testCardRowsDefaultToFiveAndAcceptACountOrAll() throws {
        XCTAssertEqual(try load("").sidebar.cardRows, 5)
        let eight = try load("sidebar:\n  card_rows: 8")
        XCTAssertEqual(eight.sidebar.cardRows, 8)
        XCTAssertTrue(eight.problems.isEmpty, "\(eight.problems)")
        for value in ["all", "'all'"] {
            let config = try load("sidebar:\n  card_rows: \(value)")
            XCTAssertNil(config.sidebar.cardRows, value)
            XCTAssertTrue(config.problems.isEmpty, "\(value): \(config.problems)")
        }
        for value in ["0", "-1", "2.5", "'5'", "true", "null", "[]", "{}", "none"] {
            let config = try load("sidebar:\n  card_rows: \(value)")
            XCTAssertEqual(config.sidebar.cardRows, 5, value)
            XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2,
                message: "sidebar.card_rows: expected a whole number of 1 or more, or all")], value)
        }
    }

    func testWindowTooltipsDefaultToAlwaysAndAcceptAllThreeModes() throws {
        XCTAssertEqual(try load("").sidebar.windowTooltips, .always)
        for (value, expected) in [("off", Config.Sidebar.WindowTooltips.off), ("'off'", .off),
                                  ("truncated", .truncated), ("always", .always)] {
            let config = try load("sidebar:\n  window_tooltips: \(value)")
            XCTAssertEqual(config.sidebar.windowTooltips, expected, value)
            XCTAssertTrue(config.problems.isEmpty, "\(value): \(config.problems)")
        }
        for value in ["true", "false", "null", "1", "[]", "{}", "sometimes"] {
            let config = try load("sidebar:\n  window_tooltips: \(value)")
            XCTAssertEqual(config.sidebar.windowTooltips, .always, value)
            XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2,
                message: "sidebar.window_tooltips: expected off, truncated or always")], value)
        }
    }

    func testSessionCardsDefaultToAnyAndAcceptOne() throws {
        XCTAssertEqual(try load("").sidebar.sessionCards, .any)
        for (value, expected) in [("one", Config.Sidebar.SessionCards.one), ("any", .any), ("'one'", .one)] {
            let config = try load("sidebar:\n  session_cards: \(value)")
            XCTAssertEqual(config.sidebar.sessionCards, expected, value)
            XCTAssertTrue(config.problems.isEmpty, "\(value): \(config.problems)")
        }
        for value in ["all", "true", "null", "1", "[]", "{}"] {
            let config = try load("sidebar:\n  session_cards: \(value)")
            XCTAssertEqual(config.sidebar.sessionCards, .any, value)
            XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2,
                message: "sidebar.session_cards: expected one or any")], value)
        }
    }

    func testPeekDoubleTapTakesMillisecondsOrFalse() throws {
        XCTAssertEqual(try load("").sidebar.peekDoubleTap, .init(tap: 0.2, gap: 0.25))
        XCTAssertEqual(try load("sidebar:\n  peek_double_tap:\n    tap: 250\n    gap: 600").sidebar.peekDoubleTap,
                       .init(tap: 0.25, gap: 0.6))
        XCTAssertEqual(try load("sidebar:\n  peek_double_tap:\n    gap: 500").sidebar.peekDoubleTap, .init(tap: 0.2, gap: 0.5))
        XCTAssertNil(try load("sidebar:\n  peek_double_tap: false").sidebar.peekDoubleTap)
        XCTAssertEqual(try load("sidebar:\n  peek_double_tap: true").sidebar.peekDoubleTap, .init())
        for bad in ["tap: 0", "tap: -1", "tap: fast", "tap: false"] {
            let config = try load("sidebar:\n  peek_double_tap:\n    \(bad)")
            XCTAssertEqual(config.sidebar.peekDoubleTap, .init(), bad)
            XCTAssertEqual(config.problems.map(\.message), ["sidebar.peek_double_tap.tap: expected positive milliseconds"], bad)
        }
        XCTAssertEqual(try load("sidebar:\n  peek_double_tap:\n    wait: 1").problems.map(\.message),
                       ["unknown key \"sidebar.peek_double_tap.wait\""])
        XCTAssertEqual(try load("sidebar:\n  peek_double_tap: 5").problems.map(\.message),
                       ["sidebar.peek_double_tap: expected a mapping"])
    }

    func testPeekHoldDelayTakesNonnegativeSeconds() throws {
        XCTAssertEqual(try load("").sidebar.peekHoldDelay, 0.3)
        XCTAssertEqual(try load("sidebar:\n  peek_hold_delay: 0.5").sidebar.peekHoldDelay, 0.5)
        XCTAssertEqual(try load("sidebar:\n  peek_hold_delay: 0").sidebar.peekHoldDelay, 0)
        for bad in ["-1", "fast", "false", ".inf"] {
            let config = try load("sidebar:\n  peek_hold_delay: \(bad)")
            XCTAssertEqual(config.sidebar.peekHoldDelay, 0.3, bad)
            XCTAssertEqual(config.problems.map(\.message), ["sidebar.peek_hold_delay: expected nonnegative seconds"], bad)
        }
    }

    func testSidebarWrongTypesReportProblemsAndKeepDefaults() throws {
        for value in ["1", "null", "[]", "wrong", "\"false\"", "'true'"] {
            let config = try load("sidebar:\n  board: \(value)\n  sessions: \(value)\n  agents: \(value)\n  panes: \(value)\n  animate_switching: \(value)")
            XCTAssertEqual(config.sidebar, Config.Sidebar(), value)
            XCTAssertEqual(config.problems.count, 5, value)
            XCTAssertEqual(config.problems.last?.message, "sidebar.animate_switching: expected a boolean", value)
            XCTAssertEqual(config.problems.first?.line, 2, value)
        }
        XCTAssertEqual(try load("sidebar: []").problems.count, 1)
        XCTAssertEqual(try load("sidebar:\n  other: true").problems.count, 1)
    }

    func testAgentsScopeDefaultsToActiveAcceptsAllAndReportsAnythingElse() throws {
        XCTAssertEqual(try load("").sidebar.agentsScope, .init(.active))
        XCTAssertEqual(try load("sidebar:\n  board: false").sidebar.agentsScope, .init(.active))
        for (value, scope) in [("active", Config.Sidebar.AgentsScope.active), ("all", .all), ("'all'", .all)] {
            let config = try load("sidebar:\n  agents_scope: \(value)")
            XCTAssertEqual(config.sidebar.agentsScope, .init(scope), value)
            XCTAssertEqual(config.problems, [], value)
        }
        for value in ["All", "every", "true", "1", "null", "[]"] {
            let config = try load("sidebar:\n  agents_scope: \(value)")
            XCTAssertEqual(config.sidebar.agentsScope, .init(.active), value)
            XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2,
                message: "sidebar.agents_scope: expected active, window or all")], value)
        }
    }

    func testAgentsAndAgentsScopeTakeAValueForEachSidebarMode() throws {
        let config = try load("""
        sidebar:
          agents:
            sessions: false
          agents_scope:
            board: all
            sessions: active
        """)
        XCTAssertEqual(config.problems, [])
        XCTAssertNil(config.sidebar.agents[.board], "a mode left out stays with the View menu")
        XCTAssertEqual(config.sidebar.agents[.sessions], false)
        XCTAssertEqual(config.sidebar.agentsScope[.board], .all)
        XCTAssertEqual(config.sidebar.agentsScope[.sessions], .active)
        XCTAssertTrue(Config.template.contains("#   #   sessions: false"))
    }

    func testAPerModeValueOfTheWrongTypeOrAnUnknownModeReportsAProblemAndKeepsTheOtherMode() throws {
        let config = try load("""
        sidebar:
          agents:
            board: yes please
            sessions: true
          agents_scope:
            board: every
            panes: all
        """)
        XCTAssertNil(config.sidebar.agents[.board])
        XCTAssertEqual(config.sidebar.agents[.sessions], true)
        XCTAssertEqual(config.sidebar.agentsScope, .init(.active))
        XCTAssertEqual(config.problems.map(\.message), [
            "sidebar.agents.board: expected a boolean",
            "sidebar.agents_scope.board: expected active, window or all",
            "unknown key \"sidebar.agents_scope.panes\"",
        ])
        XCTAssertEqual(config.problems.map(\.line), [3, 6, 7])
    }

    func testMissingOrEmptyFileGivesTheDefaults() throws {
        for config in [try load([:]), try load(""), try load("# nothing here\n\n")] {
            XCTAssertEqual(config.keybinds, .defaults)
            XCTAssertEqual(config.headerHeight, 30)
            XCTAssertEqual(config.statusLine, Config.StatusLine())
            XCTAssertEqual(config.interfaceFontSize, InterfaceFontSize(12))
            XCTAssertEqual(config.sidebarFontFamily, "system")
            XCTAssertNil(config.ghosttyConfigFile)
            XCTAssertEqual(config.problems, [])
        }
    }

    func testHeaderHeightAcceptsWholeAndFractionalPoints() throws {
        for height in [24.0, 26, 28, 28.5, 30, 40, 128] {
            let config = try load("ui:\n  header_height: \(height)")
            XCTAssertEqual(config.headerHeight, height)
            XCTAssertEqual(config.keybinds, .defaults)
            XCTAssertEqual(config.problems, [])
        }
    }

    func testStatusLineEnabledAcceptsBooleansAndDefaultsToVisible() throws {
        for text in ["", "ui: {}", "ui:\n  header_height: 26", "ui:\n  status_line: {}", "ui:\n  status_line:\n    enabled: true"] {
            let config = try load(text)
            XCTAssertTrue(config.statusLine.enabled, text)
            XCTAssertEqual(config.problems, [], text)
        }
        let hidden = try load("ui:\n  status_line:\n    enabled: false\n  header_height: 26")
        XCTAssertFalse(hidden.statusLine.enabled)
        XCTAssertEqual(hidden.headerHeight, 26)
        XCTAssertEqual(hidden.problems, [])
    }

    func testInvalidStatusLineEnabledFallsBackWithoutBlockingOtherSettings() throws {
        for value in ["", "null", "~", "0", "1", "wrong", "'false'", "'true'", "[]", "{}"] {
            let config = try load("ui:\n  status_line:\n    enabled: \(value)\n  header_height: 26")
            XCTAssertTrue(config.statusLine.enabled, value)
            XCTAssertEqual(config.headerHeight, 26, value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 3, message: "ui.status_line.enabled: expected a boolean"),
            ], value)
        }
    }

    func testStatusLineSessionWrapsByDefaultAndTakesOnlyABoolean() throws {
        for text in ["", "ui: {}", "ui:\n  status_line: {}", "ui:\n  status_line:\n    session: {}",
                     "ui:\n  status_line:\n    session:\n      wrap: true"] {
            let config = try load(text)
            XCTAssertTrue(config.statusLine.wrapsSession, text)
            XCTAssertEqual(config.problems, [], text)
        }
        let whole = try load("ui:\n  status_line:\n    session:\n      wrap: false\n  header_height: 26")
        XCTAssertFalse(whole.statusLine.wrapsSession)
        XCTAssertEqual(whole.headerHeight, 26)
        XCTAssertEqual(whole.problems, [])
        for value in ["", "null", "0", "wrong", "'false'", "[]"] {
            let config = try load("ui:\n  status_line:\n    session:\n      wrap: \(value)\n  header_height: 26")
            XCTAssertTrue(config.statusLine.wrapsSession, value)
            XCTAssertEqual(config.headerHeight, 26, value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 4, message: "ui.status_line.session.wrap: expected a boolean"),
            ], value)
        }
    }

    func testStatusLineSessionTakesOnlyWrap() throws {
        let config = try load("ui:\n  status_line:\n    window: {}\n    session:\n      cut: middle\n      wrap: false")
        XCTAssertFalse(config.statusLine.wrapsSession)
        XCTAssertEqual(config.problems.map(\.message), [
            "unknown key \"ui.status_line.window\"", "unknown key \"ui.status_line.session.cut\"",
        ])
        XCTAssertEqual(try load("ui:\n  status_line: false").problems.map(\.message), ["ui.status_line: expected a mapping"])
        XCTAssertEqual(try load("ui:\n  status_line:\n    session: false").problems.map(\.message),
                       ["ui.status_line.session: expected a mapping"])
    }

    func testFocusMarkerColorAndOpacityTakeOneValueOrOnePerAppearance() throws {
        let defaults = try load("")
        XCTAssertNil(defaults.focusMarkerColor)
        XCTAssertEqual(defaults.focusMarkerOpacity, AppearanceOpacity(light: 0.45, dark: 0.45))
        let set = try load("ui:\n  focus_marker_color: {light: '#3366ff', dark: orange}\n  focus_marker_opacity: 1")
        XCTAssertEqual(set.focusMarkerColor, .pair(light: .rgb(red: 0x33, green: 0x66, blue: 0xff), dark: .system(.orange)))
        XCTAssertEqual(set.focusMarkerOpacity, AppearanceOpacity(light: 1, dark: 1))
        XCTAssertEqual(set.problems, [])
        let pair = try load("ui:\n  focus_marker_color: Accent\n  focus_marker_opacity: {light: 0.9, dark: 0.6}")
        XCTAssertNil(pair.focusMarkerColor)
        XCTAssertEqual(pair.focusMarkerOpacity, AppearanceOpacity(light: 0.9, dark: 0.6))
        XCTAssertEqual(pair.problems, [])
        let bad = try load("ui:\n  focus_marker_opacity: 0\n  focus_marker_color: {light: blue}")
        XCTAssertEqual(bad.focusMarkerOpacity, defaults.focusMarkerOpacity)
        XCTAssertNil(bad.focusMarkerColor)
        XCTAssertEqual(bad.problems.map(\.message), [
            "ui.focus_marker_opacity: expected a number above 0 and at most 1, or a mapping with light and dark",
            "ui.focus_marker_color: missing dark",
        ])
    }

    func testInactivePaneOpacityTakesOneValueOrOnePerAppearance() throws {
        let none = AppearanceOpacity(light: 1, dark: 1)
        XCTAssertEqual(try load("").inactivePaneOpacity, none)
        let one = try load("ui:\n  inactive_pane_opacity: 0.7")
        XCTAssertEqual(one.inactivePaneOpacity, AppearanceOpacity(light: 0.7, dark: 0.7))
        XCTAssertEqual(one.problems, [])
        let pair = try load("ui:\n  inactive_pane_opacity: {light: 0.8, dark: 0.6}")
        XCTAssertEqual(pair.inactivePaneOpacity, AppearanceOpacity(light: 0.8, dark: 0.6))
        XCTAssertEqual(pair.problems, [])
        let expected = "expected a number above 0 and at most 1"
        for (value, problem) in [("0", ": \(expected), or a mapping with light and dark"),
                                 ("1.1", ": \(expected), or a mapping with light and dark"),
                                 ("weak", ": \(expected), or a mapping with light and dark"),
                                 ("{light: 0.8}", ": missing dark"), ("{light: 0.8, dark: 2}", ".dark: \(expected)")] {
            let bad = try load("ui:\n  inactive_pane_opacity: \(value)")
            XCTAssertEqual(bad.inactivePaneOpacity, none, value)
            XCTAssertEqual(bad.problems.map(\.message), ["ui.inactive_pane_opacity" + problem], value)
        }
    }

    /// The Interface font size and the Sidebar font family, as the Sidebar's roles take them.
    private func sidebar(_ config: Config) -> SidebarTypography {
        SidebarTypography(fontSize: config.interfaceFontSize, fontFamily: config.sidebarFontFamily)
    }

    private func sidebar(_ size: Double = 12, _ family: String = "system") -> SidebarTypography {
        SidebarTypography(fontSize: InterfaceFontSize(size), fontFamily: family)
    }

    func testInterfaceFontSizeAcceptsWholeAndFractionalPointsFrom9To24() throws {
        for (value, size) in [("9", 9.0), ("9.0", 9), ("9.5", 9.5), ("12", 12), ("12.5", 12.5), ("13.5", 13.5),
                              ("18", 18), ("23.75", 23.75), ("24", 24), ("24.0", 24)] {
            let config = try load("ui:\n  header_height: 26\n  font_size: \(value)")
            XCTAssertEqual(config.interfaceFontSize, InterfaceFontSize(size), value)
            XCTAssertEqual(config.sidebarFontFamily, "system", value)
            XCTAssertEqual(config.headerHeight, 26, value)
            XCTAssertEqual(config.problems, [], value)
        }
    }

    func testInvalidInterfaceFontSizeIsAProblemAtItsLineAndUses12WithoutBlockingSiblings() throws {
        for value in ["8.99", "8", "24.01", "25", "0", "-12", "1e6", ".inf", "-.inf", ".nan", "1e309", "wrong", "true",
                      "false", "", "null", "~", "[12]", "{size: 12}", "\"12\"", "!!str 12"] {
            let config = try load("""
            ui:
              header_height: 26
              font_size: \(value)
              sidebar:
                font_family: Test Sans
            keybindings:
              toggle_sidebar: cmd+e
            """)
            XCTAssertEqual(sidebar(config), sidebar(12, "Test Sans"), value)
            XCTAssertEqual(config.headerHeight, 26, value)
            XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("cmd+e"), value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 3, message: "ui.font_size: expected a number from 9 to 24 points"),
            ], value)
        }
    }

    func testUISidebarFontSizeIsGoneWithAProblemAndChangesNoSize() throws {
        for value in ["18", "12", "wrong"] {
            let config = try load("ui:\n  sidebar:\n    font_size: \(value)\n    font_family: Test Mono\n  header_height: 26")
            XCTAssertEqual(sidebar(config), sidebar(12, "Test Mono"), value)
            XCTAssertEqual(config.headerHeight, 26, value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 3, message: "ui.sidebar.font_size is gone: use ui.font_size"),
            ], value)
        }
        let both = try load("ui:\n  font_size: 15\n  sidebar:\n    font_size: 18")
        XCTAssertEqual(both.interfaceFontSize, InterfaceFontSize(15), "the removed key does not override ui.font_size")
        XCTAssertEqual(both.problems, [
            ConfigProblem(path: root, line: 4, message: "ui.sidebar.font_size is gone: use ui.font_size"),
        ])
    }

    func testARemoteConfigReadsUIFontSize() throws {
        let remote = try Config.load(path: root, isRemote: true, fontFamilies: { ["Test Sans"] }) { _ in
            "ui:\n  font_size: 18\n  sidebar:\n    font_family: Test Sans"
        }.get()
        XCTAssertEqual(sidebar(remote), sidebar(18, "Test Sans"))
        XCTAssertTrue(remote.problems.isEmpty)
        let invalid = try Config.load(path: root, isRemote: true) { _ in "ui:\n  font_size: 30" }.get()
        XCTAssertEqual(invalid.interfaceFontSize, InterfaceFontSize())
        XCTAssertEqual(invalid.problems.map(\.message), ["ui.font_size: expected a number from 9 to 24 points"])
    }

    func testSidebarFamilyUsesCanonicalCaseAndTrimsWhitespace() throws {
        for (value, expected) in [("system", "system"), ("\" SyStEm \"", "system"),
                                  ("Test Sans", "Test Sans"), ("\" test SANS \"", "Test Sans"),
                                  ("'TEST MONO'", "Test Mono")] {
            let config = try load("ui:\n  sidebar:\n    font_family: \(value)")
            XCTAssertEqual(sidebar(config), sidebar(12, expected))
            XCTAssertEqual(config.problems, [])
        }
    }

    func testSidebarFamilyRequiresARealNonemptyYamlString() throws {
        for value in ["", "null", "~", "false", "true", "123", "12.5", "[]", "{}", "\"\"", "'   '",
                      "\"Test\\nSans\"", "\"Test\\tSans\"", "!!int 12"] {
            let config = try load("ui:\n  font_size: 18\n  sidebar:\n    font_family: \(value)")
            XCTAssertEqual(sidebar(config), sidebar(18), value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 4, message: "ui.sidebar.font_family: expected a nonempty font family name"),
            ], value)
        }
        // Numeric/boolean-looking strings remain strings, not coerced scalars.
        for value in ["\"123\"", "\"true\"", "!!str 123"] {
            let config = try Config.load(path: root, fontFamilies: { ["123", "true"] }) {
                _ in "ui:\n  sidebar:\n    font_family: \(value)"
            }.get()
            XCTAssertTrue(["123", "true"].contains(config.sidebarFontFamily))
            XCTAssertEqual(config.problems, [])
        }
    }

    func testUnavailableSidebarFamilyFallsBackWithoutBlockingSize() throws {
        for name in ["Missing Font", "TestSans-Regular", "/fonts/Test.ttf"] {
            let config = try load("ui:\n  font_size: 18\n  sidebar:\n    font_family: \" \(name) \"")
            XCTAssertEqual(sidebar(config), sidebar(18))
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 4, message: "ui.sidebar.font_family: font family \"\(name)\" is not installed"),
            ])
        }
    }

    func testSidebarMappingAndUnknownKeysKeepValidSiblings() throws {
        for value in ["12", "[]", "null", "system"] {
            let config = try load("ui:\n  sidebar: \(value)\n  header_height: 26\n  font_size: 18")
            XCTAssertEqual(sidebar(config), sidebar(18))
            XCTAssertEqual(config.headerHeight, 26)
            XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 2, message: "ui.sidebar: expected a mapping")])
        }
        let config = try load("ui:\n  font_size: 18\n  sidebar:\n    font_weight: bold\n    font_family: Test Mono")
        XCTAssertEqual(sidebar(config), sidebar(18, "Test Mono"))
        XCTAssertEqual(config.problems, [ConfigProblem(path: root, line: 4, message: "unknown key \"ui.sidebar.font_weight\"")])
    }

    func testInterfaceFontSizeReloadRetainsLastGoodOnSyntaxErrorsAndResetsRemovedValues() throws {
        var loaded = LoadedConfig()
        func update(_ text: String?) {
            loaded.update(with: Config.load(path: root, fontFamilies: { ["Test Sans"] }) { _ in text })
        }
        update("ui:\n  font_size: 18\n  sidebar:\n    font_family: Test Sans")
        XCTAssertEqual(sidebar(loaded.config), sidebar(18, "Test Sans"))
        update("ui: [")
        XCTAssertEqual(sidebar(loaded.config), sidebar(18, "Test Sans"))
        XCTAssertEqual(loaded.problems.count, 1)
        update("keybindings: {}")
        XCTAssertEqual(sidebar(loaded.config), sidebar(), "removing ui.font_size restores 12")
        XCTAssertEqual(loaded.problems, [])
    }

    func testGhosttysCmdNOpensNoAppWindowUnlessTheConfigGivesItToNewAppWindow() throws {
        XCTAssertFalse(Keybinds.defaults.suppressesDefaultAppWindowShortcut(trigger("cmd+n"), focus: nil))
        let unbound = try load("keybindings:\n  new_topic: []")
        XCTAssertNil(unbound.keybinds.action(for: trigger("cmd+n"), focus: nil))
        XCTAssertEqual(unbound.keybinds.firstTrigger(for: .newAppWindow), trigger("cmd+shift+n"))
        XCTAssertTrue(unbound.keybinds.suppressesDefaultAppWindowShortcut(trigger("cmd+n"), focus: nil))
        let swapped = try load("keybindings:\n  new_app_window: cmd+n\n  new_topic: cmd+shift+n")
        XCTAssertEqual(swapped.keybinds.action(for: trigger("cmd+n"), focus: nil), .newAppWindow)
        XCTAssertEqual(swapped.keybinds.action(for: trigger("cmd+shift+n"), focus: nil), .newTopic)
        XCTAssertFalse(swapped.keybinds.suppressesDefaultAppWindowShortcut(trigger("cmd+n"), focus: nil))
        let disabled = try load("keybindings:\n  new_app_window: []")
        XCTAssertNil(disabled.keybinds.firstTrigger(for: .newAppWindow))
        XCTAssertNil(disabled.keybinds.action(for: trigger("cmd+shift+n"), focus: nil))
        for config in [unbound, swapped, disabled] { XCTAssertTrue(config.problems.isEmpty) }
    }

    func testPaneAndBrowserKeybindsActOnlyWithTheirSidesFocus() throws {
        let config = try load("")
        let expected: [(ConfigAction, [String], PanelLayout.Side)] = [
            (.toggleZoomPane, ["cmd+m"], .terminal),
            (.splitPaneRight, ["cmd+d"], .terminal),
            (.splitPaneDown, ["cmd+shift+d"], .terminal),
            (.splitPaneLeft, [], .terminal),
            (.splitPaneUp, [], .terminal),
            (.splitWindowRight, [], .terminal),
            (.splitWindowDown, [], .terminal),
            (.equalizePanes, [], .terminal),
            (.resizePaneLeft, [], .terminal),
            (.resizePaneRight, [], .terminal),
            (.resizePaneUp, [], .terminal),
            (.resizePaneDown, [], .terminal),
            (.selectPaneLeft, [], .terminal),
            (.selectPaneRight, [], .terminal),
            (.selectPaneUp, [], .terminal),
            (.selectPaneDown, [], .terminal),
            (.selectPanePrevious, [], .terminal),
            (.selectPaneNext, [], .terminal),
            (.findInPane, ["cmd+f"], .terminal),
            (.findInPage, ["cmd+f"], .browser),
            (.selectNextTab, ["cmd+shift+right_bracket", "ctrl+tab"], .browser),
            (.selectPrevTab, ["cmd+shift+left_bracket", "ctrl+shift+tab"], .browser),
            (.browserBack, ["cmd+left_bracket"], .browser),
            (.browserForward, ["cmd+right_bracket"], .browser),
        ]
        for (action, spellings, side) in expected {
            XCTAssertEqual(config.keybinds.triggers[action] ?? [], spellings.map(trigger), action.rawValue)
            XCTAssertEqual(action.requiredFocus, side, action.rawValue)
            XCTAssertTrue(action.acts(whileFocus: KeyFocus(side)), action.rawValue)
            XCTAssertFalse(action.acts(whileFocus: side == .terminal ? KeyFocus.browser : .terminal), action.rawValue)
            XCTAssertFalse(action.acts(whileFocus: nil), action.rawValue)
        }
        XCTAssertFalse(ConfigAction.findInPane.acts(whileFocus: .chatView), "a Terminal key acts in the Chat View")
        XCTAssertFalse(ConfigAction.toggleZoomPane.acts(whileFocus: .chatView))
        for action: ConfigAction in [.splitPaneRight, .splitPaneDown, .splitPaneLeft, .splitPaneUp, .splitWindowRight, .splitWindowDown] {
            XCTAssertTrue(action.acts(whileFocus: .chatView), action.rawValue)
            XCTAssertTrue(action.acts(whileFocus: .terminal), action.rawValue)
            XCTAssertFalse(action.acts(whileFocus: .browser), action.rawValue)
        }
        XCTAssertEqual(Keybinds.defaults.action(for: trigger("cmd+d"), focus: .chatView), .splitPaneRight)
        XCTAssertNil(Keybinds.defaults.action(for: trigger("cmd+f"), focus: .chatView))
        XCTAssertNil(ConfigAction.selectNextTopicWindow.requiredFocus)
        XCTAssertNil(ConfigAction.toggleLastWindow.requiredFocus)
        XCTAssertEqual(config.keybinds.triggers[.toggleLastWindow] ?? [], [])
        for focus: KeyFocus? in [.terminal, .browser, .chatView, nil] {
            XCTAssertTrue(ConfigAction.selectNextTopicWindow.acts(whileFocus: focus))
            XCTAssertTrue(ConfigAction.toggleLastWindow.acts(whileFocus: focus))
        }
        let custom = try load("keybindings:\n  resize_pane_left: ctrl+cmd+left\n  browser_back: cmd+left_bracket")
        XCTAssertEqual(custom.keybinds.action(for: trigger("ctrl+cmd+left"), focus: .terminal), .resizePaneLeft)
        XCTAssertNil(custom.keybinds.action(for: trigger("ctrl+cmd+left"), focus: .browser))
        XCTAssertEqual(custom.keybinds.action(for: trigger("cmd+left_bracket"), focus: .browser), .browserBack)
        XCTAssertNil(custom.keybinds.action(for: trigger("cmd+left_bracket"), focus: .terminal))
        XCTAssertEqual(custom.problems, [])
        let claimed = try load("keybindings:\n  select_prev_topic_window: cmd+left_bracket")
        XCTAssertEqual(claimed.keybinds.action(for: trigger("cmd+left_bracket"), focus: .browser), .selectPrevTopicWindow)
        XCTAssertNil(claimed.keybinds.firstTrigger(for: .browserBack))
    }

    func testInvalidHeaderHeightUsesTheDefaultAndReportsTheLine() throws {
        for value in ["23.99", "0", "-1", ".inf", "-.inf", ".nan", "1e309", "wrong", "false", "", "null", "[28]", "{height: 28}", "\"28\""] {
            let config = try load("ui:\n  header_height: \(value)\nkeybindings:\n  toggle_sidebar: cmd+e")
            XCTAssertEqual(config.headerHeight, 30, value)
            XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("cmd+e"), value)
            XCTAssertEqual(config.problems, [
                ConfigProblem(path: root, line: 2, message: "ui.header_height: expected a finite number of at least 24 points"),
            ], value)
        }
    }

    func testAgentColorsDefaultToGrayBlueRedOrange() throws {
        let colors = try load("").agentColors
        XCTAssertEqual(colors[.working], .single(.system(.gray)))
        XCTAssertEqual(colors[.done], .single(.system(.blue)))
        XCTAssertEqual(colors[.failed], .single(.system(.red)))
        XCTAssertEqual(colors[.blocked], .single(.system(.orange)))
    }

    func testAgentColorsTakeASystemColorNameOrAQuotedHexValue() throws {
        let config = try load("""
        ui:
          agent_colors:
            working: Teal
            done: '#3366FF'
            failed: "#a1b2c3"
        """)
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.agentColors[.working], .single(.system(.teal)))
        XCTAssertEqual(config.agentColors[.done], .single(.rgb(red: 0x33, green: 0x66, blue: 0xff)))
        XCTAssertEqual(config.agentColors[.failed], .single(.rgb(red: 0xa1, green: 0xb2, blue: 0xc3)))
        XCTAssertEqual(config.agentColors[.blocked], .single(.system(.orange)))
        for name in SystemColorName.allCases {
            XCTAssertEqual(try load("ui:\n  agent_colors:\n    done: \(name.rawValue)").agentColors[.done], .single(.system(name)))
        }
    }

    func testAnInvalidAgentColorKeepsTheDefaultAndAnUnknownKeyIsAProblem() throws {
        let config = try load("""
        ui:
          agent_colors:
            working: accent
            done: #3366ff
            failed: '#12345'
            blocked: 7
            idle: gray
        """)
        XCTAssertEqual(config.agentColors, AgentColors())
        let expected = "expected one of blue, orange, red, green, yellow, purple, pink, teal, gray, or a quoted '#RRGGBB', "
            + "or a mapping with light and dark"
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 3, message: "ui.agent_colors.working: " + expected),
            ConfigProblem(path: root, line: 4, message: "ui.agent_colors.done: " + expected),
            ConfigProblem(path: root, line: 5, message: "ui.agent_colors.failed: " + expected),
            ConfigProblem(path: root, line: 6, message: "ui.agent_colors.blocked: " + expected),
            ConfigProblem(path: root, line: 7, message: "unknown key \"ui.agent_colors.idle\""),
        ])
    }

    func testFindColorsTakeOneColorAndKeepTheDefaultOfAKeyLeftOut() throws {
        XCTAssertEqual(try load("").findColors, FindColors())
        let config = try load("""
        ui:
          find_colors:
            match: yellow
            current: '#444422'
        """)
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.findColors.match, .system(.yellow))
        XCTAssertEqual(config.findColors.current, .rgb(red: 0x44, green: 0x44, blue: 0x22))
    }

    /// `browser.vim_keys: false` takes the Vim Keys script out of what the next page of every Tab loads.
    @MainActor
    func testVimKeysOffLeaveTheirScriptOutOfTheNextPage() throws {
        func loadsVimKeys() -> Bool {
            BrowserPageScripts.userContentController.userScripts.contains { $0.source == BrowserPageScripts.vimKeysSource }
        }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-vim-keys-\(UUID().uuidString).yaml").path
        try "browser:\n  vim_keys: false\n".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        // Every ConfigStore applies its Config to the shared scripts: one with no file gives them back their default.
        defer { _ = ConfigStore(path: path + ".none") }
        _ = ConfigStore(path: path)
        XCTAssertFalse(loadsVimKeys(), "a new page gets Vim Keys with browser.vim_keys off")
        _ = ConfigStore(path: path + ".none")
        XCTAssertTrue(loadsVimKeys(), "the default turned Vim Keys off")
    }

    func testAFindColorPairOrInvalidColorKeepsTheDefaultAndAnUnknownKeyIsAProblem() throws {
        let config = try load("""
        ui:
          find_colors:
            match: {light: yellow, dark: '#444422'}
            current: bright
            selected: red
        """)
        XCTAssertEqual(config.findColors, FindColors())
        let expected = "expected one of blue, orange, red, green, yellow, purple, pink, teal, gray, or a quoted '#RRGGBB'"
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 3, message: "ui.find_colors.match: " + expected),
            ConfigProblem(path: root, line: 4, message: "ui.find_colors.current: " + expected),
            ConfigProblem(path: root, line: 5, message: "unknown key \"ui.find_colors.selected\""),
        ])
    }

    func testTheFindBarKeysAreKeybindingsOfTheirOwn() throws {
        let defaults = try load("")
        XCTAssertEqual(defaults.findKeybinds.action(for: trigger("enter")), .next)
        XCTAssertEqual(defaults.findKeybinds.action(for: trigger("shift+enter")), .prev)
        XCTAssertEqual(defaults.findKeybinds.action(for: trigger("escape")), .close)
        XCTAssertEqual(defaults.keybinds.action(for: trigger("cmd+g"), focus: .terminal), .toggleGitView)
        XCTAssertEqual(defaults.keybinds.action(for: trigger("cmd+g"), focus: .browser), .toggleGitView)
        let config = try load("""
        keybindings:
          toggle_git_view: cmd+shift+g
          find:
            next: [enter, cmd+g]
            prev: enter
            close: []
            done: escape
        """)
        XCTAssertEqual(config.findKeybinds.triggers[.next], [trigger("enter"), trigger("cmd+g")])
        XCTAssertEqual(config.findKeybinds.triggers[.prev], [])
        XCTAssertNil(config.findKeybinds.action(for: trigger("escape")))
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+shift+g"), focus: .terminal), .toggleGitView)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 5, message: "enter is already bound to next"),
            ConfigProblem(path: root, line: 7, message: "unknown find action \"done\""),
        ])
    }

    func testAnAgentColorCanBeAPairForLightAndDarkAppearance() throws {
        let config = try load("""
        ui:
          agent_colors:
            done: {light: '#3366ff', dark: Teal}
            failed:
              dark: '#a1b2c3'
              light: red
        """)
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.agentColors[.done], .pair(light: .rgb(red: 0x33, green: 0x66, blue: 0xff), dark: .system(.teal)))
        XCTAssertEqual(config.agentColors[.failed], .pair(light: .system(.red), dark: .rgb(red: 0xa1, green: 0xb2, blue: 0xc3)),
                       "key order does not matter")
    }

    func testABadColorPairIsAProblemWithItsLineAndKeepsTheDefault() throws {
        let config = try load("""
        ui:
          agent_colors:
            working: {light: blue}
            done: {light: blue, dark: blue, dim: gray}
            failed: {light: accent, dark: blue}
            blocked: {}
        """)
        XCTAssertEqual(config.agentColors, AgentColors(), "a pair with a problem leaves the color out")
        let expected = "expected one of blue, orange, red, green, yellow, purple, pink, teal, gray, or a quoted '#RRGGBB'"
        XCTAssertEqual(config.problems.map { "\($0.line): \($0.message)" }, [
            "3: ui.agent_colors.working: missing dark",
            "4: unknown key \"ui.agent_colors.done.dim\"",
            "5: ui.agent_colors.failed.light: " + expected,
            "6: ui.agent_colors.blocked: missing light and dark",
        ])
    }

    func testUISectionRequiresAMappingAndReportsUnknownKeys() throws {
        XCTAssertEqual(try load("ui: 28").problems, [
            ConfigProblem(path: root, line: 1, message: "ui: expected a mapping"),
        ])
        let config = try load("ui:\n  header_height: 26\n  header_width: 80")
        XCTAssertEqual(config.headerHeight, 26)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 3, message: "unknown key \"ui.header_width\""),
        ])
    }

    func testAListBindsEveryTriggerAndTheFirstIsShown() throws {
        let config = try load("""
        keybindings:
          toggle_browser: [cmd+e, ctrl+cmd+b]
        """)
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+e"), focus: nil), .toggleBrowser)
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+cmd+b"), focus: nil), .toggleBrowser)
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+b"), focus: nil))
        XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleBrowser), trigger("cmd+e"))
    }

    func testAnEmptyListLeavesTheActionWithNoKeybinding() throws {
        let config = try load("""
        keybindings:
          toggle_browser: []
        """)
        XCTAssertNil(config.keybinds.firstTrigger(for: .toggleBrowser))
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+b"), focus: nil))
        XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("cmd+s"))
        XCTAssertEqual(config.problems, [])
    }

    func testATriggerListedForOneActionIsTakenFromTheDefaultsOfAnother() throws {
        let config = try load("""
        keybindings:
          toggle_browser: cmd+s
        """)
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+s"), focus: nil), .toggleBrowser)
        XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("ctrl+cmd+s"))
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+b"), focus: nil))
        XCTAssertEqual(config.problems, [])
    }

    func testTheSameTriggerUnderTwoActionsStaysWithTheFirst() throws {
        let config = try load("""
        keybindings:
          toggle_browser: cmd+e
          toggle_sidebar:
            - cmd+e
            - cmd+j
        """)
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+e"), focus: nil), .toggleBrowser)
        XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("cmd+j"))
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 4, message: "cmd+e is already bound to toggle_browser"),
        ])
    }

    func testProblemLinesCountFromOne() throws {
        XCTAssertEqual(try load("nope: 1").problems, [
            ConfigProblem(path: root, line: 1, message: "unknown section \"nope\""),
        ])
    }

    func testValuesThatCannotApplyAreProblemsAndTheRestApplies() throws {
        let config = try load("""
        fonts:
          size: 12
        ghostty:
          font_size: 14
        # comment
        keybindings:
          toggle_everything: cmd+e
          toggle_sidebar: hyper+s
          toggle_browser:
            - cmd+j
            - [cmd+k]
            - meta+b
        """)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 1, message: "unknown section \"fonts\""),
            ConfigProblem(path: root, line: 4, message: "unknown key \"ghostty.font_size\""),
            ConfigProblem(path: root, line: 7, message: "unknown action \"toggle_everything\""),
            ConfigProblem(path: root, line: 8, message: "bad trigger \"hyper+s\": unknown modifier \"hyper\""),
            ConfigProblem(path: root, line: 11, message: "toggle_browser: expected a trigger or a list of triggers"),
            ConfigProblem(path: root, line: 12, message: "bad trigger \"meta+b\": unknown modifier \"meta\""),
        ])
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+e"), focus: nil))
        XCTAssertEqual(config.keybinds.firstTrigger(for: .toggleSidebar), trigger("cmd+s"))
        XCTAssertEqual(config.keybinds.triggers[.toggleBrowser], [trigger("cmd+j")])
    }

    func testValuesOfTheWrongTypeAreProblems() throws {
        XCTAssertEqual(try load("keybindings: cmd+s").problems, [
            ConfigProblem(path: root, line: 1, message: "keybindings: expected a mapping"),
        ])
        XCTAssertEqual(try load("- keybindings").problems, [
            ConfigProblem(path: root, line: 1, message: "the Config: expected a mapping"),
        ])
        let config = try load("""
        ghostty:
          config_file: [a, b]
        keybindings:
          toggle_sidebar:
          toggle_browser: {cmd: b}
        """)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 2, message: "ghostty.config_file: expected a path"),
            ConfigProblem(path: root, line: 4, message: "toggle_sidebar: expected a trigger or a list of triggers"),
            ConfigProblem(path: root, line: 5, message: "toggle_browser: expected a trigger or a list of triggers"),
        ])
        XCTAssertNil(config.ghosttyConfigFile)
        XCTAssertEqual(config.keybinds, Keybinds.defaults)
    }

    func testGhosttyConfigFileResolvesAgainstTheConfigAndExpandsHome() throws {
        let relative = try load([
            root: "ghostty:\n  config_file: ../ghostty/personal",
            "/cfg/ghostty/personal": "",
        ])
        XCTAssertEqual(relative.ghosttyConfigFile, "/cfg/ghostty/personal")
        XCTAssertEqual(relative.problems, [])

        let home = NSHomeDirectory()
        let fromHome = try load([
            root: "ghostty:\n  config_file: ~/ghostty/work",
            "\(home)/ghostty/work": "",
        ])
        XCTAssertEqual(fromHome.ghosttyConfigFile, "\(home)/ghostty/work")
        XCTAssertEqual(fromHome.problems, [])
    }

    func testAMissingGhosttyConfigFileIsAProblem() throws {
        let config = try load("ghostty:\n  config_file: /nowhere")
        XCTAssertEqual(config.ghosttyConfigFile, "/nowhere")
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 2, message: "ghostty.config_file /nowhere: not found"),
        ])
    }

    func testAGhosttyThemeIsOneThemeOrALightAndDarkPair() throws {
        XCTAssertNil(try load("").ghosttyTheme)

        let one = try load("ghostty:\n  theme: Builtin Solarized Dark")
        XCTAssertEqual(one.ghosttyTheme, "Builtin Solarized Dark")
        XCTAssertEqual(one.problems, [])

        let pair = try load("ghostty:\n  theme:\n    light: iTerm2 Solarized Light\n    dark: Dracula")
        XCTAssertEqual(pair.ghosttyTheme, "light:iTerm2 Solarized Light,dark:Dracula")
        XCTAssertEqual(pair.problems, [])

        let lightOnly = try load("ghostty:\n  theme: {light: Nord Light}")
        XCTAssertEqual(lightOnly.ghosttyTheme, "light:Nord Light,dark:Dracula")
        XCTAssertEqual(lightOnly.problems, [])
    }

    func testAnInvalidGhosttyThemeIsAProblemAndKeepsTheDefault() throws {
        let config = try load("""
        ghostty:
          theme:
            light: Nord Light
            dark: "a,b"
            dusk: Nord
        """)
        XCTAssertNil(config.ghosttyTheme)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 4, message: "ghostty.theme.dark: expected a theme name"),
            ConfigProblem(path: root, line: 5, message: "unknown key \"ghostty.theme.dusk\""),
        ])

        let empty = try load("ghostty:\n  theme: ''")
        XCTAssertNil(empty.ghosttyTheme)
        XCTAssertEqual(empty.problems, [ConfigProblem(path: root, line: 2, message: "ghostty.theme: expected a theme name")])
    }

    func testASyntaxErrorFailsTheWholeRead() {
        let badIndent = Config.load(path: root) { _ in "keybindings:\n  toggle_sidebar: cmd+s\n toggle_browser: cmd+b\n" }
        XCTAssertThrowsError(try badIndent.get()) { error in
            XCTAssertEqual((error as? ConfigSyntaxError)?.problem.line, 3)
            XCTAssertEqual((error as? ConfigSyntaxError)?.problem.path, root)
        }
        let duplicate = Config.load(path: root) { _ in "keybindings:\n  toggle_sidebar: cmd+s\n  toggle_sidebar: cmd+j\n" }
        XCTAssertThrowsError(try duplicate.get()) { error in
            XCTAssertEqual((error as? ConfigSyntaxError)?.problem.message, "duplicate key toggle_sidebar")
        }
    }

    func testASyntaxErrorKeepsTheLastGoodConfigAndShowsOnlyItself() throws {
        var loaded = LoadedConfig()
        loaded.update(with: Config.load(path: root) { _ in "keybindings:\n  toggle_browser: cmd+e\nnope: 1" })
        let good = loaded.config
        XCTAssertEqual(good.keybinds.firstTrigger(for: .toggleBrowser), trigger("cmd+e"))
        XCTAssertEqual(loaded.problems.map(\.message), ["unknown section \"nope\""])

        let syntaxError = Config.load(path: root) { _ in "keybindings: [" }
        loaded.update(with: syntaxError)
        XCTAssertEqual(loaded.config, good)
        XCTAssertThrowsError(try syntaxError.get()) { error in
            XCTAssertEqual(loaded.problems, [(error as! ConfigSyntaxError).problem])
        }

        loaded.update(with: Config.load(path: root) { _ in nil })
        XCTAssertEqual(loaded.config.keybinds, Keybinds.defaults)
        XCTAssertEqual(loaded.problems, [])
    }

    func testTriggersParseGhosttyNames() throws {
        XCTAssertEqual(try KeyTrigger("cmd+shift+left_bracket"), KeyTrigger(modifiers: [.command, .shift], key: .character("[")))
        XCTAssertEqual(try KeyTrigger("ctrl+cmd+s"), KeyTrigger(modifiers: [.control, .command], key: .character("s")))
        XCTAssertEqual(try KeyTrigger("control+command+S"), try KeyTrigger("ctrl+cmd+s"))
        XCTAssertEqual(try KeyTrigger("digit_1"), KeyTrigger(modifiers: [], key: .character("1")))
        XCTAssertEqual(try KeyTrigger("opt+left"), KeyTrigger(modifiers: .option, key: .special(.left)))
        XCTAssertEqual(try KeyTrigger("cmd+shift+left_bracket").symbol, "⇧⌘[")
        XCTAssertEqual(try KeyTrigger("ctrl+cmd+s").symbol, "⌃⌘S")
        XCTAssertThrowsError(try KeyTrigger("cmd+"))
        XCTAssertThrowsError(try KeyTrigger("cmd+nope"))
        XCTAssertThrowsError(try KeyTrigger("meta+s"))
    }

    func testTriggersNameTheKeyThatTypesTheCharacterWithCommandOnTheLayout() throws {
        let russian = try XCTUnwrap(KeyboardLayout(inputSourceID: "com.apple.keylayout.Russian"))
        let abc = try XCTUnwrap(KeyboardLayout(inputSourceID: "com.apple.keylayout.ABC"))
        let keyP: UInt16 = 0x23, keyS: UInt16 = 0x01, key1: UInt16 = 0x12
        func pressed(_ flags: NSEvent.ModifierFlags, _ keyCode: UInt16, _ layout: KeyboardLayout) throws -> KeyTrigger {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                      windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                      isARepeat: false, keyCode: keyCode))
            return try XCTUnwrap(KeyTrigger(event, layout: layout))
        }
        XCTAssertEqual(try pressed(.command, keyP, russian), trigger("cmd+p"), "the key labelled P types з, and ⌘ types p")
        XCTAssertEqual(try pressed([.command, .shift], keyP, russian), trigger("cmd+shift+p"))
        XCTAssertEqual(try pressed([.control, .command], keyS, russian), trigger("ctrl+cmd+s"))
        XCTAssertEqual(try pressed([.command, .shift], key1, russian), trigger("cmd+shift+1"), "⇧ types !, which is not the key's name")
        XCTAssertEqual(try pressed(.command, keyP, abc), trigger("cmd+p"))
        XCTAssertEqual(try pressed([.command, .shift], key1, abc), trigger("cmd+shift+1"))
    }

    func testTopicInsertPositionIsGoneAndTheProblemSaysWhereATopicGoes() throws {
        for value in ["top", "bottom"] {
            XCTAssertEqual(try load("topics:\n  insert_position: " + value).problems, [ConfigProblem(
                path: root, line: 2, message: "topics.insert_position is gone: a new Topic goes directly above the Bench line, and a returning Topic goes first below it")])
        }
    }

    func testTheTopicsViewKeysAreReadAsTheBoardWithAProblemThatNamesTheNewKey() throws {
        let config = try load("sidebar:\n  topics: false\n  agents:\n    topics: false\n    sessions: true")
        XCTAssertFalse(config.sidebar.board, "the old key still turns the Board view off")
        XCTAssertEqual(config.sidebar.agents[.board], false)
        XCTAssertEqual(config.sidebar.agents[.sessions], true)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 2, message: "sidebar.topics is now sidebar.board: rename the key"),
            ConfigProblem(path: root, line: 4, message: "sidebar.agents.topics is now sidebar.agents.board: rename the key"),
        ])
        XCTAssertEqual(try load("sidebar:\n  board: false\n  agents:\n    board: false").problems, [])
    }

    func testTheLockActionsAreGoneAndEachProblemNamesWhatToUse() throws {
        let config = try load("""
        keybindings:
          toggle_lock: cmd+l
          command_palette:
            lock_session: alt+8
            unlock_session: alt+9
        """)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 2, message: "toggle_lock is gone: use unbench and bench in keybindings.command_palette, "
                + "or move_topic_up on the opened No Topic Session"),
            ConfigProblem(path: root, line: 4, message: "lock_session is gone: use unbench"),
            ConfigProblem(path: root, line: 5, message: "unlock_session is gone: use bench"),
        ])
        XCTAssertNil(config.keybinds.action(for: trigger("cmd+l"), focus: nil))
        XCTAssertNil(config.paletteKeybinds.action(for: trigger("alt+8")))
    }

    func testChooseInPlayAndMakeGuestAreGoneAndEachProblemNamesTheNewAction() throws {
        let config = try load("""
        keybindings:
          choose_in_play: ctrl+alt+7
          command_palette:
            make_guest: alt+9
        """)
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 2, message: "choose_in_play is gone: use choose_unbenched"),
            ConfigProblem(path: root, line: 4, message: "make_guest is gone: use unbench"),
        ])
        XCTAssertEqual(config.keybinds.action(for: trigger("shift+alt+cmd+s"), focus: nil), .chooseUnbenched, "the default key stays")
        XCTAssertNil(config.keybinds.action(for: trigger("ctrl+alt+7"), focus: nil))
    }

    func testRaiseAndLowerTheBenchLineHaveNoDefaultKeysAndTakeTheKeysTheConfigGives() throws {
        XCTAssertEqual(try load("").keybinds.triggers[.raiseBenchLine], [])
        XCTAssertEqual(try load("").keybinds.triggers[.lowerBenchLine], [])
        let config = try load("keybindings:\n  raise_bench_line: ctrl+alt+up\n  lower_bench_line: ctrl+alt+down")
        XCTAssertEqual(config.problems, [])
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+alt+up"), focus: nil), .raiseBenchLine)
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+alt+down"), focus: nil), .lowerBenchLine)
    }

    func testMoveBenchLineAboveAndBelowHaveNoDefaultKeysAndTakeTheKeysTheConfigGives() throws {
        XCTAssertEqual(try load("").keybinds.triggers[.moveBenchLineAbove], [])
        XCTAssertEqual(try load("").keybinds.triggers[.moveBenchLineBelow], [])
        let config = try load("keybindings:\n  move_bench_line_above: ctrl+alt+u\n  move_bench_line_below: ctrl+alt+d")
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+alt+u"), focus: nil), .moveBenchLineAbove)
        XCTAssertEqual(config.keybinds.action(for: trigger("ctrl+alt+d"), focus: nil), .moveBenchLineBelow)
    }

    func testTopicsInPlayIsAConfigProblemThatNamesTheBenchLineWhateverItsValue() throws {
        XCTAssertEqual(try load("").problems, [])
        for value in ["4", "0", "2.5", "three", ""] {
            XCTAssertEqual(try load("topics:\n  in_play: " + value).problems, [ConfigProblem(
                path: root, line: 2, message: "topics.in_play is gone: the Bench line splits the cards, and you move it in the Sidebar")], value)
        }
    }

    func testTopicsForgetSettledOlderThanTakesAWholeNumberOfOneOrMoreAndIsFourteenWhenAbsent() throws {
        XCTAssertEqual(try load("").topics.forgetSettledOlderThan, 14)
        XCTAssertEqual(try load("topics:\n  forget_settled_older_than: 30").topics.forgetSettledOlderThan, 30)
        XCTAssertEqual(try load("topics:\n  forget_settled_older_than: 1").topics.forgetSettledOlderThan, 1)
        XCTAssertEqual(try load("topics:\n  forget_settled_older_than:").topics.forgetSettledOlderThan, 14)
        for value in ["0", "-2", "2.5", "two weeks", "true"] {
            let bad = try load("topics:\n  forget_settled_older_than: " + value)
            XCTAssertEqual(bad.topics.forgetSettledOlderThan, 14, value)
            XCTAssertEqual(bad.problems, [ConfigProblem(path: root, line: 2, message: "topics.forget_settled_older_than: expected a whole number of 1 or more")], value)
        }
    }

    func testTopicSessionOrderTakesOldestOrNewestFirstAndReportsAnythingElse() throws {
        XCTAssertEqual(try load("").topics.sessionOrder, .oldestFirst)
        XCTAssertEqual(try load("topics:\n  session_order: newest_first").topics.sessionOrder, .newestFirst)
        let bad = try load("topics:\n  session_order: manual")
        XCTAssertEqual(bad.topics.sessionOrder, .oldestFirst)
        XCTAssertEqual(bad.problems, [ConfigProblem(path: root, line: 2, message: "topics.session_order: expected oldest_first or newest_first")])
    }

    func testTheKeybindingsTheTemplateShowsAreTheDefaults() throws {
        let shown = Config.template.split(separator: "\n").filter { line in
            ConfigAction.allCases.contains { line.hasPrefix("#   \($0.rawValue):") }
        }.map { $0.dropFirst() }
        XCTAssertEqual(shown.count, ConfigAction.allCases.count)
        let config = try load("keybindings:\n" + shown.joined(separator: "\n"))
        XCTAssertEqual(config.keybinds, Keybinds.defaults)
        XCTAssertEqual(config.problems, [])
    }

    // MARK: Config Overrides (ADR 0075)

    private let local = "/cfg/muxify/local.yaml"

    func testOneOverrideOrAListAppliesOnTopAndALaterOneWins() throws {
        let one = try load([
            root: "override: local.yaml\nui:\n  header_height: 26\n  pulse: false",
            local: "ui:\n  header_height: 28",
        ])
        XCTAssertEqual(one.headerHeight, 28)
        XCTAssertFalse(one.pulse)
        XCTAssertEqual(one.overrides, [local])
        XCTAssertEqual(one.problems, [])

        let home = NSHomeDirectory()
        let list = try load([
            root: "override: [~/work.yaml, /etc/muxify/this.yaml]\nui:\n  header_height: 26",
            home + "/work.yaml": "ui:\n  header_height: 28\n  focus_marker: true",
            "/etc/muxify/this.yaml": "ui:\n  header_height: 32",
        ])
        XCTAssertEqual(list.headerHeight, 32)
        XCTAssertTrue(list.focusMarker)
        XCTAssertEqual(list.overrides, [home + "/work.yaml", "/etc/muxify/this.yaml"])
        XCTAssertEqual(list.problems, [])
    }

    func testAnOverrideMergesMappingsAndReplacesListsAndSingleValuesWhole() throws {
        let config = try load([
            root: """
            override: local.yaml
            sessions:
              paths:
                - path: ~/Dev
                - path: ~/Shared
            browser:
              history: true
              vim_keys: false
            keybindings:
              toggle_sidebar_mode: [ctrl+cmd+t, shift+cmd+y]
            """,
            local: """
            sessions:
              paths:
                - path: ~/Machine
            browser:
              history: false
            keybindings:
              toggle_sidebar_mode: []
            """,
        ])
        XCTAssertEqual(config.sessionRoots.map(\.path), ["~/Machine"])
        XCTAssertFalse(config.browser.history)
        XCTAssertFalse(config.browser.vimKeys)
        XCTAssertNil(config.keybinds.firstTrigger(for: .toggleSidebarMode))
        XCTAssertNil(config.keybinds.action(for: trigger("ctrl+cmd+t"), focus: nil))
        XCTAssertNil(config.keybinds.action(for: trigger("alt+cmd+t"), focus: nil))
        XCTAssertEqual(config.problems, [])
    }

    func testAKeyOnlyAnOverrideAddsComesAfterTheConfigsKeysForAContestedTrigger() throws {
        let config = try load([
            root: "override: local.yaml\nkeybindings:\n  toggle_browser: cmd+e",
            local: "keybindings:\n  toggle_sidebar_mode: cmd+e\n  toggle_browser: [cmd+e]",
        ])
        XCTAssertEqual(config.keybinds.action(for: trigger("cmd+e"), focus: nil), .toggleBrowser)
        XCTAssertEqual(config.problems, [ConfigProblem(path: local, line: 2, message: "cmd+e is already bound to toggle_browser")])
    }

    func testAMissingOverrideIsSkippedAndABadOrNestedOverrideIsAProblem() throws {
        var reads: [String] = []
        let files = [
            root: "override:\n  - missing.yaml\n  - 1\n  - \"\"\n  - a: b\n  - local.yaml",
            local: "ui:\n  header_height: 28\noverride: /cfg/other.yaml",
            "/cfg/other.yaml": "ui:\n  header_height: 32",
        ]
        let config = try Config.load(path: root) { reads.append($0); return files[$0] }.get()
        XCTAssertEqual(config.headerHeight, 28)
        XCTAssertEqual(config.overrides, ["/cfg/muxify/missing.yaml", local])
        XCTAssertFalse(reads.contains("/cfg/other.yaml"))
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 3, message: "override: expected a path or a list of paths"),
            ConfigProblem(path: root, line: 4, message: "override: expected a path or a list of paths"),
            ConfigProblem(path: root, line: 5, message: "override: expected a path or a list of paths"),
            ConfigProblem(path: local, line: 3, message: "override: only the Config can name Config Overrides"),
        ])

        let mapping = try load([root: "override:\n  path: local.yaml", local: "ui:\n  header_height: 28"])
        XCTAssertEqual(mapping.headerHeight, 30)
        XCTAssertEqual(mapping.overrides, [])
        XCTAssertEqual(mapping.problems, [ConfigProblem(path: root, line: 2, message: "override: expected a path or a list of paths")])
    }

    func testASyntaxErrorInAnOverrideShowsItsPathAndKeepsTheLastGoodConfig() throws {
        var loaded = LoadedConfig()
        var override = "ui:\n  header_height: 28"
        func update() {
            loaded.update(with: Config.load(path: root) { [root: "override: local.yaml", self.local: override][$0] })
        }
        update()
        XCTAssertEqual(loaded.config.headerHeight, 28)
        let good = loaded.config

        override = "ui:\n  header_height: 32\n  header_height: 26"
        update()
        XCTAssertEqual(loaded.config, good)
        XCTAssertEqual(loaded.problems.map(\.path), [local])
        XCTAssertEqual(loaded.problems.map(\.line), [2])
    }

    func testAProblemInAnOverrideShowsItsPathAndARelativePathStartsAtItsFolder() throws {
        let override = "/cfg/local/muxify.yaml"
        let config = try load([
            root: "override: ../local/muxify.yaml\nui:\n  header_height: 26\nnope: 1",
            override: "zap: 1\nghostty:\n  config_file: ghostty\nsessions:\n  paths:\n    - path: projects\nzip: 2",
            "/cfg/local/ghostty": "",
        ])
        XCTAssertEqual(config.ghosttyConfigFile, "/cfg/local/ghostty")
        XCTAssertEqual(config.sessionRoots.map(\.path), ["/cfg/local/projects"])
        XCTAssertEqual(config.problems, [
            ConfigProblem(path: root, line: 4, message: "unknown section \"nope\""),
            ConfigProblem(path: override, line: 1, message: "unknown section \"zap\""),
            ConfigProblem(path: override, line: 7, message: "unknown section \"zip\""),
        ])
    }

    @MainActor func testTheConfigStoreReloadsWhenAnOverrideOrTheOverrideListChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.yaml").path
        let local = directory.appendingPathComponent("local.yaml").path
        let other = directory.appendingPathComponent("other.yaml").path
        var time = 1_000_000.0
        // A distinct modification time for each write, so two writes within the clock's resolution still differ.
        func write(_ text: String, to file: String) throws {
            try text.write(toFile: file, atomically: true, encoding: .utf8)
            time += 1
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: file)
        }
        try write("override: local.yaml\nui:\n  header_height: 26", to: path)
        let store = ConfigStore(path: path)
        XCTAssertEqual(store.config.overrides, [local])
        XCTAssertTrue(store.watched.files.contains(path))
        XCTAssertTrue(store.watched.files.contains(local), "a missing Override is watched")
        var reloaded = await store.reloadIfFilesChanged()
        XCTAssertFalse(reloaded)

        try write("ui:\n  header_height: 28", to: local)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "creating an Override reloads")
        XCTAssertEqual(store.config.headerHeight, 28)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertFalse(reloaded)

        try write("ui:\n  header_height: 30", to: local)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "editing an Override reloads")
        XCTAssertEqual(store.config.headerHeight, 30)

        try FileManager.default.removeItem(atPath: local)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "deleting an Override reloads")
        XCTAssertEqual(store.config.headerHeight, 26)

        try write("override: other.yaml\nui:\n  header_height: 26", to: path)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "changing the override list reloads")
        XCTAssertTrue(store.watched.files.contains(other))
        XCTAssertFalse(store.watched.files.contains(local))
        // The reload stamped the old list before it read; the next look settles on the new one.
        await store.reloadIfFilesChanged()
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertFalse(reloaded)
        try write("ui:\n  header_height: 32", to: other)
        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "the next look watches the new list")
        XCTAssertEqual(store.config.headerHeight, 32)
    }

    /// Each look waits at its first read while the gate is closed, so the gate's reads show how many looks run.
    @MainActor func testASlowReadHoldsNeitherTheMainThreadNorASecondLook() async throws {
        let directory = try TestDirectory()
        let path = directory.url.appendingPathComponent("config.yaml").path
        try write("ui:\n  header_height: 26", to: path, savedAt: 1)
        let gate = ReadGate()
        defer { gate.open() }
        let clock = VirtualScheduler()
        let store = ConfigStore(path: path, scheduler: clock, read: gate.read)
        store.watchFiles()

        gate.close()
        try write("ui:\n  header_height: 28", to: path, savedAt: 2)
        clock.advance(by: .seconds(2))
        await eventually("the look did not read off the main thread") { !gate.readsOffTheMainThread.isEmpty }
        clock.advance(by: .seconds(10))
        // The wait runs the main thread's work, and a second look would add a read.
        let reads = await settled("the reads did not settle") { gate.readsOffTheMainThread }
        XCTAssertEqual(reads.count, 1, "the timer starts no look while one waits")
        XCTAssertEqual(store.config.headerHeight, 26)

        gate.open()
        await eventually("the look did not reload") { store.config.headerHeight == 28 }

        try write("ui:\n  header_height: 30", to: path, savedAt: 3)
        await eventually("the timer did not look again") {
            clock.advance(by: .seconds(2))
            return store.config.headerHeight == 30
        }
    }

    @MainActor func testALookThatAReloadOvertakesIsThrownAway() async throws {
        let directory = try TestDirectory()
        let path = directory.url.appendingPathComponent("config.yaml").path
        try write("ui:\n  header_height: 26", to: path, savedAt: 1)
        let gate = ReadGate()
        defer { gate.open() }
        let store = ConfigStore(path: path, read: gate.read)

        gate.close()
        let look = Task { await store.reloadIfFilesChanged() }
        await eventually("the look did not start") { !gate.readsOffTheMainThread.isEmpty }
        try write("ui:\n  header_height: 28", to: path, savedAt: 2)
        store.reload()
        XCTAssertEqual(store.config.headerHeight, 28, "a reload applies at once, also while a look waits")

        // The look takes its stamp after the gate opens, so it sees this save, but it is thrown away.
        try write("ui:\n  header_height: 30", to: path, savedAt: 3)
        gate.open()
        var reloaded = await look.value
        XCTAssertFalse(reloaded)
        XCTAssertEqual(store.config.headerHeight, 28)

        reloaded = await store.reloadIfFilesChanged()
        XCTAssertTrue(reloaded, "the next look finds the save")
        XCTAssertEqual(store.config.headerHeight, 30)
    }

    private func write(_ text: String, to file: String, savedAt time: TimeInterval) throws {
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: file)
    }
}

/// A file read that waits while the gate is closed. The main thread's reads never wait, so a look that reads on the
/// main thread fails its test instead of hanging it.
private final class ReadGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isClosed = false
    private var reads: [String] = []

    /// The paths read off the main thread since the gate last closed.
    var readsOffTheMainThread: [String] { condition.withLock { reads } }

    func close() {
        condition.withLock {
            isClosed = true
            reads = []
        }
    }

    func open() {
        condition.withLock {
            isClosed = false
            condition.broadcast()
        }
    }

    @Sendable func read(_ path: String) -> String? {
        if !Thread.isMainThread {
            condition.withLock {
                reads.append(path)
                while isClosed { condition.wait() }
            }
        }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }
}

final class ConfigFileSetTests: XCTestCase {
    func testIncludesResolveAgainstTheIncludingFile() {
        let files = [
            "/g/config": """
            font-size = 12
            config-file = keys/more
            """,
            "/g/keys/more": "config-file = \"../last\"",
            "/g/last": "",
        ]
        XCTAssertEqual(ConfigFileSet(root: "/g/config") { files[$0] }.files, ["/g/config", "/g/keys/more", "/g/last"])
    }

    func testMissingIncludesAreStillWatched() {
        let files = ["/g/config": "config-file = ?optional\nconfig-file = required"]
        XCTAssertEqual(ConfigFileSet(root: "/g/config") { files[$0] }.files, ["/g/config", "/g/optional", "/g/required"])
    }

    func testAnIncludeCycleIsReadOnce() {
        let files = ["/g/config": "config-file = other", "/g/other": "config-file = config"]
        var reads: [String] = []
        let set = ConfigFileSet(root: "/g/config") { reads.append($0); return files[$0] }
        XCTAssertEqual(set.files, ["/g/config", "/g/other"])
        XCTAssertEqual(reads, ["/g/config", "/g/other"])
    }
}
