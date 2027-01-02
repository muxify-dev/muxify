import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class AppWindowsTests: XCTestCase {
    private static let config = """
    remote_environments:
      - name: Home
        host: home.example
        username: test
    """
    private static let home = RemoteEnvironment(name: "Home", host: "home.example", username: "test")
    private static let localOnly = ShownEnvironmentNames(showsLocal: true, remotes: [])
    private static let homeOnly = ShownEnvironmentNames(showsLocal: false, remotes: ["Home"])
    private static let localAndHome = ShownEnvironmentNames(showsLocal: true, remotes: ["Home"])
    /// The UserDefaults suite of the App Windows that `withWindows` builds.
    private var defaults: UserDefaults!

    @MainActor func testAppWindowsHaveIndependentStoresAndTerminalHosts() throws {
        try withWindows { windows, _ in
            let firstRequest = AppWindowRequest()
            let first = windows.store(for: firstRequest)
            let secondRequest = AppWindowRequest()
            let second = windows.store(for: secondRequest)
            XCTAssertNotEqual(firstRequest.id, secondRequest.id)
            XCTAssertFalse(first === second)
            XCTAssertFalse(first.terminalHost === second.terminalHost)

            let firstWindow = FocusWindow()
            let secondWindow = FocusWindow()
            firstWindow.contentView = first.terminalHost
            secondWindow.contentView = second.terminalHost
            defer { firstWindow.contentView = nil; secondWindow.contentView = nil }
            XCTAssertTrue(first.terminalHost.window === firstWindow)
            XCTAssertTrue(second.terminalHost.window === secondWindow)
        }
    }

    @MainActor func testOnlyTheFirstAppWindowUsesTheRememberedEnvironment() throws {
        try withWindows { windows, _ in
            defaults.set("Home", forKey: "selectedEnvironment")
            let remembered = AppWindows(configStore: windows.configStore, defaults: defaults, visitStore: isolatedVisits())
            var opened: [AppWindowRequest] = []
            remembered.openWindow = { opened.append($0) }
            remembered.openFirstWindow()
            remembered.newWindow()
            XCTAssertEqual(opened.map(\.environmentName), ["Home", nil])
            XCTAssertNotEqual(opened.first?.id, opened.last?.id)
            let finished = expectation(description: "remembered workspace cleanup")
            remembered.shutdown { finished.fulfill() }
            wait(for: [finished], timeout: 3)
        }
    }

    @MainActor func testARestoredRequestMakesOneAppWindowOnAnEnvironmentTheConfigHas() throws {
        try withWindows { windows, _ in
            var opened: [AppWindowRequest] = []
            windows.openWindow = { opened.append($0) }
            let request = AppWindowRequest(environmentName: "Gone")
            let window = try XCTUnwrap(windows.restoreWindow(for: request))
            let store = windows.store(for: request)
            XCTAssertTrue(windows.restoreWindow(for: request) === window)
            XCTAssertTrue(windows.store(for: request) === store)
            XCTAssertNil(store.activeEnvironment)
            XCTAssertEqual(store.shouldConsumeOpenRequests?(), true)
            windows.openFirstWindow()
            XCTAssertTrue(opened.isEmpty, "launch opened a default App Window beside the restored one")
        }
    }

    @MainActor func testDuplicateNativeRegistrationCannotReplaceTheOwningWindow() throws {
        try withWindows { windows, _ in
            let request = AppWindowRequest()
            let store = windows.store(for: request)
            let owner = FocusWindow()
            let duplicate = FocusWindow()
            owner.contentView = store.terminalHost
            defer { owner.contentView = nil }
            windows.register(owner, for: request.id)
            windows.register(duplicate, for: request.id)
            windows.openWindow = { _ in XCTFail("The original native window must remain registered") }
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: duplicate)
            windows.handle(try XCTUnwrap(URL(string: "muxify://select?session=main")))
            XCTAssertEqual(owner.focusRequests, 1)
            XCTAssertEqual(duplicate.focusRequests, 0)
            XCTAssertTrue(windows.focusedStore === store)
            XCTAssertTrue(store.terminalHost.window === owner)
        }
    }

    @MainActor func testRepeatedSessionUrlsFocusTheExistingLocalWithoutMovingItsTerminalHost() throws {
        try withWindows { windows, _ in
            let firstRequest = AppWindowRequest()
            let first = windows.store(for: firstRequest)
            let firstWindow = FocusWindow()
            firstWindow.contentView = first.terminalHost
            let secondRequest = AppWindowRequest()
            let second = windows.store(for: secondRequest)
            let secondWindow = FocusWindow()
            secondWindow.contentView = second.terminalHost
            defer { firstWindow.contentView = nil; secondWindow.contentView = nil }
            windows.register(firstWindow, for: firstRequest.id)
            windows.register(secondWindow, for: secondRequest.id)
            firstWindow.makeKeyAndOrderFront(nil)
            windows.openWindow = { _ in XCTFail("A session URL must reuse the focused Local App Window") }
            let url = try XCTUnwrap(URL(string: "muxify://select?session=my%20project"))
            for _ in 0..<3 { windows.handle(url) }
            XCTAssertEqual(firstWindow.focusRequests, 4)
            // A link that names a Window acts in the same App Window too.
            windows.handle(try XCTUnwrap(URL(string: "muxify://select?window=%401")))
            XCTAssertEqual(firstWindow.focusRequests, 5)
            XCTAssertEqual(secondWindow.focusRequests, 0)
            XCTAssertTrue(windows.focusedStore === first)
            XCTAssertTrue(first.terminalHost.window === firstWindow)
            XCTAssertTrue(second.terminalHost.window === secondWindow)
        }
    }

    @MainActor func testOnlyTheKeyAppWindowWritesColourReports() throws {
        try withWindows { windows, _ in
            let firstRequest = AppWindowRequest(), secondRequest = AppWindowRequest()
            let first = windows.store(for: firstRequest), second = windows.store(for: secondRequest)
            let firstWindow = FocusWindow(), secondWindow = FocusWindow()
            windows.register(firstWindow, for: firstRequest.id)
            windows.register(secondWindow, for: secondRequest.id)
            XCTAssertTrue(first.writesColourReports, "the first App Window, focused as it registered, writes none")
            XCTAssertFalse(second.writesColourReports)

            secondWindow.makeKeyAndOrderFront(nil)
            XCTAssertFalse(first.writesColourReports, "an App Window that is no longer key still writes")
            XCTAssertTrue(second.writesColourReports, "the key App Window writes none")
        }
    }

    @MainActor func testSessionUrlReusesLocalWhenRemoteIsFocused() throws {
        try withWindows { windows, _ in
            let localRequest = AppWindowRequest()
            let local = windows.store(for: localRequest)
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let remote = windows.store(for: remoteRequest)
            let localWindow = FocusWindow()
            let remoteWindow = FocusWindow()
            localWindow.contentView = local.terminalHost
            remoteWindow.contentView = remote.terminalHost
            defer { localWindow.contentView = nil; remoteWindow.contentView = nil }
            windows.register(localWindow, for: localRequest.id)
            windows.register(remoteWindow, for: remoteRequest.id)
            remoteWindow.makeKeyAndOrderFront(nil)
            windows.openWindow = { _ in XCTFail("A Local App Window already exists") }
            windows.handle(try XCTUnwrap(URL(string: "muxify://select?session=main")))
            XCTAssertEqual(localWindow.focusRequests, 1)
            XCTAssertTrue(windows.focusedStore === local)
            XCTAssertEqual(remote.environmentName, "Home")
            XCTAssertTrue(remote.terminalHost.window === remoteWindow)
        }
    }

    /// ADR 0158: the Environment menu's show switch changes only the App Window whose store turned it, and opens no
    /// window. The last shown Environment of each App Window stays shown.
    @MainActor func testAShowSwitchChangesOnlyItsOwnAppWindow() throws {
        try withWindows(showing: nil) { windows, _ in
            let home = Self.home
            let first = windows.store(for: AppWindowRequest()), second = windows.store(for: AppWindowRequest())
            windows.openWindow = { _ in XCTFail("a show switch opens no App Window") }
            XCTAssertEqual(first.environmentsToShow, [nil], "with no switch kept, only Local is shown")
            XCTAssertEqual(first.environmentMenu.map(\.title), ["Local: Live", "Home: Hidden"])
            XCTAssertEqual(first.environmentMenu.map(\.canToggle), [false, true], "the last shown Environment stays shown")

            first.toggleShown("Home")
            XCTAssertEqual(first.environmentsToShow, [nil, home])
            XCTAssertEqual(first.environmentMenu.map(\.canToggle), [true, true])
            XCTAssertNil(first.activeEnvironment, "the Location stays where it is")
            XCTAssertEqual(second.environmentsToShow, [nil], "the switch changed another App Window")

            // Local is hidden in one App Window while it is the only one shown in the other.
            first.toggleShown(nil)
            XCTAssertEqual(first.environmentsToShow, [home], "Local can be hidden too")
            XCTAssertEqual(second.environmentsToShow, [nil])
            first.toggleShown("Home")
            first.onToggleShown?("Home")
            second.toggleShown(nil)
            second.onToggleShown?(nil)
            XCTAssertEqual(first.environmentsToShow, [home], "the last shown Environment stays shown")
            XCTAssertEqual(second.environmentsToShow, [nil], "the last shown Environment stays shown")
        }
    }

    /// This Mac keeps the switches of the App Window that was focused last, for the next launch.
    @MainActor func testThisMacKeepsTheSwitchesOfTheAppWindowFocusedLast() throws {
        try withWindows(showing: nil) { windows, _ in
            @MainActor func kept() -> ShownEnvironmentNames { ShownEnvironmentNames(defaults: defaults, remembered: nil) }
            let requests = [AppWindowRequest(shown: Self.localOnly), AppWindowRequest(shown: Self.localAndHome)]
            let first = windows.store(for: requests[0]), second = windows.store(for: requests[1])
            let firstWindow = FocusWindow(), secondWindow = FocusWindow()
            windows.register(firstWindow, for: requests[0].id)
            windows.register(secondWindow, for: requests[1].id)
            XCTAssertEqual(kept(), Self.localOnly, "the first App Window took focus as it registered")

            second.toggleShown(nil)
            XCTAssertEqual(second.environmentsToShow, [Self.home])
            XCTAssertEqual(kept(), Self.localOnly, "a switch in an App Window without focus was kept")
            secondWindow.makeKeyAndOrderFront(nil)
            XCTAssertEqual(kept(), Self.homeOnly, "focus did not keep the App Window's switches")
            second.toggleShown(nil)
            XCTAssertEqual(kept(), Self.localAndHome, "a switch in the focused App Window was not kept")
            first.toggleShown("Home")
            first.toggleShown(nil)
            XCTAssertEqual(kept(), Self.localAndHome)
            firstWindow.makeKeyAndOrderFront(nil)
            XCTAssertEqual(kept(), Self.homeOnly)
        }
    }

    @MainActor func testANewAppWindowCopiesTheFocusedOnesSwitchesAndIsIndependentAfterThat() throws {
        try withWindows(showing: Self.homeOnly) { windows, _ in
            // The remembered Environment is only for the first App Window of a launch.
            defaults.set("Home", forKey: "selectedEnvironment")
            var opened: [AppWindowRequest] = []
            windows.openWindow = { opened.append($0) }
            @MainActor func newStore() throws -> WorkspaceStore {
                windows.newWindow()
                return windows.store(for: try XCTUnwrap(opened.last))
            }
            let unfocused = try newStore()
            XCTAssertEqual(unfocused.environmentsToShow, [Self.home], "with no focused App Window, the kept switches")
            XCTAssertEqual(unfocused.activeEnvironment, Self.home, "Local is hidden, so the first shown Environment")

            let request = AppWindowRequest(environmentName: "Home", shown: Self.localAndHome)
            let focused = windows.store(for: request)
            let window = FocusWindow()
            windows.register(window, for: request.id)
            XCTAssertEqual(defaults.string(forKey: "selectedEnvironment"), "Home")
            let copy = try newStore()
            XCTAssertEqual(copy.environmentsToShow, [nil, Self.home])
            XCTAssertNil(copy.activeEnvironment, "a new App Window opens on Local while it shows Local")
            XCTAssertEqual(unfocused.environmentsToShow, [Self.home])

            copy.toggleShown("Home")
            XCTAssertEqual(copy.environmentsToShow, [nil])
            XCTAssertEqual(focused.environmentsToShow, [nil, Self.home], "a switch in the copy changed the first")
            focused.toggleShown(nil)
            XCTAssertEqual(focused.environmentsToShow, [Self.home])
            XCTAssertEqual(copy.environmentsToShow, [nil], "a switch in the first changed the copy")

            let third = try newStore()
            XCTAssertEqual(third.environmentsToShow, [Self.home])
            XCTAssertEqual(third.activeEnvironment, Self.home)
        }
    }

    /// The first App Window of a launch that restored none.
    @MainActor func testLaunchOpensTheRememberedEnvironmentWhileItIsShownElseTheFirstShownOne() throws {
        let office = RemoteEnvironment(name: "Office", host: "office.example", username: "test")
        let both = ShownEnvironmentNames(showsLocal: false, remotes: ["Home", "Office"])
        let cases: [(name: String, shown: ShownEnvironmentNames, remembered: String?, shows: [RemoteEnvironment?], on: RemoteEnvironment?)] = [
            ("remembered and shown", both, "Office", [Self.home, office], office),
            ("remembered and shown beside Local", Self.localAndHome, "Home", [nil, Self.home], Self.home),
            ("remembered but hidden", Self.localAndHome, "Office", [nil, Self.home], nil),
            ("remembered but hidden, and Local too", Self.homeOnly, "Office", [Self.home], Self.home),
            ("remembered but not configured", both, "Gone", [Self.home, office], Self.home),
            ("Local remembered but hidden", both, nil, [Self.home, office], Self.home),
        ]
        for each in cases {
            try withWindows(showing: each.shown, remembering: each.remembered, config: Self.config(of: [Self.home, office])) { windows, _ in
                try assertLaunch(of: windows, shows: each.shows, on: each.on, each.name)
            }
        }
    }

    /// Before any switch was turned, only the Environment that the app opens at launch is shown: nothing changes.
    @MainActor func testWithNoSwitchKeptOnlyTheEnvironmentOpenedLastIsShown() throws {
        let cases: [(name: String, remembered: String?, on: RemoteEnvironment?)] = [
            ("remembered", "Home", Self.home), ("remembered but not configured", "Gone", nil), ("none remembered", nil, nil),
        ]
        for each in cases {
            try withWindows(showing: nil, remembering: each.remembered) { windows, _ in
                try assertLaunch(of: windows, shows: [each.on], on: each.on, each.name)
            }
        }
    }

    @MainActor private func assertLaunch(of windows: AppWindows, shows shown: [RemoteEnvironment?], on environment: RemoteEnvironment?,
                                         _ name: String, line: UInt = #line) throws {
        var opened: [AppWindowRequest] = []
        windows.openWindow = { opened.append($0) }
        windows.openFirstWindow()
        XCTAssertEqual(opened.count, 1, name, line: line)
        let store = windows.store(for: try XCTUnwrap(opened.first, name, line: line))
        XCTAssertEqual(store.environmentsToShow, shown, name, line: line)
        XCTAssertEqual(store.activeEnvironment, environment, name, line: line)
    }

    /// A launch argument is a string, as the verify suites pass the switches: NO hides Local.
    func testTheSwitchesOfLaunchArgumentsAreRead() {
        let defaults = isolatedDefaults()
        defaults.set(["Home"], forKey: "shownRemoteEnvironments")
        for (argument, showsLocal) in [("NO", false), ("YES", true)] {
            defaults.set(argument, forKey: "shownLocalEnvironment")
            XCTAssertEqual(ShownEnvironmentNames(defaults: defaults, remembered: nil),
                           ShownEnvironmentNames(showsLocal: showsLocal, remotes: ["Home"]))
        }
    }

    // MARK: Restore

    @MainActor func testEachRestoredAppWindowHasItsOwnSwitchesAndItsSavedEnvironment() throws {
        let fakes = FakeWindowLinks()
        try withWindows(terminals: fakes.terminals, links: fakes.links) { windows, _ in
            let requests = [AppWindowRequest(environmentName: "Home"), AppWindowRequest(), AppWindowRequest(environmentName: "Home")]
            let native = try requests.map { try XCTUnwrap(windows.restoreWindow(for: $0)) }
            windows.store(for: requests[1]).toggleShown("Home")
            windows.store(for: requests[2]).toggleShown(nil)
            var archives = try native.map(Self.archive)
            // An Environment that was Active but is not shown.
            archives.append(try Self.archive(AppWindowRequest(environmentName: "Home", shown: Self.localOnly)))

            try withWindows(showing: Self.localOnly, terminals: fakes.terminals, links: fakes.links) { relaunched, _ in
                let stores = try archives.map { try Self.restore($0, in: relaunched) }
                XCTAssertEqual(stores.map(\.environmentsToShow), [[nil, Self.home], [nil], [Self.home], [nil]])
                XCTAssertEqual(stores.map(\.activeEnvironment), [Self.home, nil, Self.home, nil])
            }
        }
    }

    /// Restore state from a version whose App Windows shared the switches has none.
    @MainActor func testRestoreStateWithoutSwitchesTakesTheOnesKeptAtLaunch() throws {
        let fakes = FakeWindowLinks()
        try withWindows(showing: Self.localAndHome, terminals: fakes.terminals, links: fakes.links) { windows, _ in
            let current = AppWindowRequest(shown: Self.localOnly)
            _ = try Self.restore(try Self.archive(current), in: windows)
            XCTAssertEqual(windows.focusedID, current.id)
            XCTAssertEqual(ShownEnvironmentNames(defaults: defaults, remembered: nil), Self.localOnly,
                           "the restored App Window took focus and kept its own switches")
            for name in ["Home", nil] {
                let store = try Self.restore(try Self.archive(AppWindowRequest(environmentName: name)), in: windows)
                XCTAssertEqual(store.environmentsToShow, [nil, Self.home])
                XCTAssertEqual(store.activeEnvironment?.name, name)
            }
        }
    }

    @MainActor func testASwitchInvalidatesTheRestoreStateOfItsOwnWindowOnly() throws {
        try withWindows { windows, _ in
            let requests = [AppWindowRequest(), AppWindowRequest()]
            let stores = requests.map(windows.store(for:))
            let native = [FocusWindow(), FocusWindow()]
            for (request, window) in zip(requests, native) { windows.register(window, for: request.id) }
            native.forEach { $0.invalidations = 0 }
            stores[1].toggleShown("Home")
            XCTAssertNil(stores[1].activeEnvironment, "the Active Environment does not move")
            XCTAssertEqual(native.map(\.invalidations), [0, 1])
        }
    }

    /// The restore state that AppKit keeps for a window: its own controller encodes it.
    @MainActor private static func archive(_ window: NSWindow) throws -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        try XCTUnwrap(window.delegate as? AppWindowController).window(window, willEncodeRestorableState: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func archive(_ request: AppWindowRequest) throws -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        AppWindowRestoration.encode(request, in: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    /// The store of the App Window that `archive` brings back in `windows`.
    @MainActor private static func restore(_ archive: Data, in windows: AppWindows) throws -> WorkspaceStore {
        let window = try XCTUnwrap(AppWindowRestoration.window(from: NSKeyedUnarchiver(forReadingFrom: archive), in: windows))
        return try XCTUnwrap(window.delegate as? AppWindowController).workspaceStore
    }

    // MARK: URLs

    private static let localURLs = ["muxify://select?session=main", "muxify://open?window=@1&url=https://example.com",
                                    "muxify://topic/forget?topic=none"]

    /// A `select`, `open` or `topic` URL acts on Local, and turns no switch of an App Window.
    @MainActor func testALocalUrlWithNoLocationOnLocalOpensAnAppWindowThere() throws {
        // The new App Window has the focused one's switches while they show Local, also with its Location on a Host.
        for (shown, copied) in [(Self.homeOnly, [nil]), (Self.localAndHome, [nil, Self.home])] {
            for url in Self.localURLs {
                try withWindows { windows, _ in
                    let request = AppWindowRequest(environmentName: "Home", shown: shown)
                    let remote = windows.store(for: request)
                    windows.register(FocusWindow(), for: request.id)
                    let before = remote.environmentsToShow
                    var opened: [AppWindowRequest] = []
                    windows.openWindow = { opened.append($0) }
                    windows.handle(try XCTUnwrap(URL(string: url)))
                    XCTAssertEqual(opened.count, 1, url)
                    let local = windows.store(for: try XCTUnwrap(opened.first))
                    XCTAssertNil(local.activeEnvironment, "\(url) acts on Local")
                    XCTAssertEqual(local.environmentsToShow, copied, url)
                    XCTAssertEqual(remote.environmentsToShow, before, "\(url) turned a switch")
                    XCTAssertEqual(remote.activeEnvironment, Self.home)
                }
            }
        }
    }

    @MainActor func testALocalUrlUsesTheAppWindowWhoseLocationIsOnLocal() throws {
        for url in Self.localURLs {
            try withWindows { windows, _ in
                let requests = [AppWindowRequest(shown: Self.localOnly), AppWindowRequest(environmentName: "Home", shown: Self.localAndHome)]
                let stores = requests.map(windows.store(for:))
                let native = [FocusWindow(), FocusWindow()]
                for (request, window) in zip(requests, native) { windows.register(window, for: request.id) }
                native[1].makeKeyAndOrderFront(nil)
                windows.openWindow = { _ in XCTFail("\(url): an App Window has its Location on Local") }
                windows.handle(try XCTUnwrap(URL(string: url)))
                XCTAssertEqual(native.map(\.focusRequests), [1, 1], url)
                XCTAssertTrue(windows.focusedStore === stores[0], url)
                XCTAssertEqual(stores.map(\.environmentsToShow), [[nil], [nil, Self.home]], url)
            }
        }
    }

    /// `host` names a machine: its Environment by name, or by the first label of its SSH host, or this Mac.
    @MainActor func testASelectUrlWithAHostActsOnTheEnvironmentOfThatMachine() throws {
        for (machine, environment) in [("home", Self.home), ("DESKTOP", Self.home), ("desktop.tail.example", Self.home),
                                       ("This-Mac", nil), ("local", nil)] {
            // The new App Window has the focused one's switches while they show the Environment, else only that one.
            for (shown, copied) in [(Self.localAndHome, [nil, Self.home]),
                                    (environment == nil ? Self.homeOnly : Self.localOnly, [environment])] {
                try withHostWindows { windows in
                    let focused = AppWindowRequest(environmentName: environment == nil ? "Home" : nil, shown: shown)
                    let store = windows.store(for: focused)
                    windows.register(FocusWindow(), for: focused.id)
                    let before = (store.activeEnvironment, store.environmentsToShow)
                    var opened: [AppWindowRequest] = []
                    windows.openWindow = { opened.append($0) }
                    windows.handle(try XCTUnwrap(URL(string: "muxify://select?host=\(machine)&session=main")))
                    XCTAssertEqual(opened.count, 1, machine)
                    let new = windows.store(for: try XCTUnwrap(opened.first))
                    XCTAssertEqual(new.activeEnvironment?.name, environment?.name, machine)
                    XCTAssertEqual(new.environmentsToShow?.map { $0?.name }, copied.map { $0?.name }, machine)
                    XCTAssertEqual(store.activeEnvironment, before.0, "\(machine) moved another App Window")
                    XCTAssertEqual(store.environmentsToShow, before.1, "\(machine) turned a switch")
                }
            }
        }
    }

    @MainActor func testASelectUrlWithAHostUsesTheAppWindowThatIsOnIt() throws {
        try withHostWindows { windows in
            let requests = [AppWindowRequest(), AppWindowRequest(environmentName: "Home")]
            let native = [FocusWindow(), FocusWindow()]
            for (request, window) in zip(requests, native) {
                _ = windows.store(for: request)
                windows.register(window, for: request.id)
            }
            native[0].makeKeyAndOrderFront(nil)
            windows.openWindow = { _ in XCTFail("an App Window is on Home") }
            windows.handle(try XCTUnwrap(URL(string: "muxify://select?host=desktop&window=@1")))
            XCTAssertEqual(native.map(\.focusRequests), [1, 1])
            XCTAssertEqual(windows.focusedID, requests[1].id)
        }
    }

    @MainActor func testASelectUrlWithAHostThatNoEnvironmentIsOnSaysSoAndSelectsNothing() throws {
        let present = ModalAlert.present
        defer { ModalAlert.present = present }
        var alerts: [ModalAlert.Request] = []
        ModalAlert.present = { alerts.append($0); return 0 }
        try withHostWindows { windows in
            let request = AppWindowRequest()
            _ = windows.store(for: request)
            let window = FocusWindow()
            windows.register(window, for: request.id)
            windows.openWindow = { _ in XCTFail("the URL opened an App Window") }
            for query in ["host=laptop", "host=", "host"] {
                windows.handle(try XCTUnwrap(URL(string: "muxify://select?\(query)&session=main")))
            }
            XCTAssertEqual(alerts.map(\.title), ["No Environment is on “laptop”", "No Environment is on “”", "No Environment is on “”"])
            XCTAssertEqual(alerts.first?.text.contains("Local, Home"), true, "the alert does not name the Environments")
            XCTAssertEqual(window.focusRequests, 0)
        }
    }

    /// App Windows on This-Mac, with Home on the machine `desktop`.
    @MainActor private func withHostWindows(_ body: (AppWindows) throws -> Void) throws {
        try withWindows(config: Self.config.replacingOccurrences(of: "home.example", with: "desktop.tail.example")) { windows, _ in
            windows.machineName = "this-mac.local"
            try body(windows)
        }
    }

    @MainActor func testToggleBrowserActsOnAFocusedHostAndAnUnsupportedUrlDoesNothing() throws {
        let fakes = FakeWindowLinks()
        try withWindows(terminals: fakes.terminals, links: fakes.links) { windows, _ in
            let request = AppWindowRequest(environmentName: "Home", shown: Self.homeOnly)
            let store = windows.store(for: request)
            let hosted = HostedWindow(AppWindowView(id: request.id, store: store, windows: windows), size: NSSize(width: 1000, height: 700))
            defer { hosted.close() }
            windows.register(hosted.window, for: request.id)
            windows.openWindow = { _ in XCTFail("the URL opened an App Window") }
            eventually("the App Window shows no Window of the Host") {
                hosted.root.layoutSubtreeIfNeeded()
                return store.presentedWindow != nil
            }
            XCTAssertFalse(store.presentedLayout.shows(.browser))
            windows.handle(try XCTUnwrap(URL(string: "muxify://settings")))
            XCTAssertFalse(store.presentedLayout.shows(.browser))
            windows.handle(try XCTUnwrap(URL(string: "muxify://toggle-browser")))
            XCTAssertTrue(store.presentedLayout.shows(.browser), "toggle-browser did not reach the focused App Window")
            XCTAssertEqual(store.activeEnvironment, Self.home)
            XCTAssertEqual(store.environmentsToShow, [Self.home])
        }
    }

    // MARK: The Environment selector

    /// VoiceOver turns the menu's switches with named actions of the badge.
    @MainActor func testTheEnvironmentSelectorHasAnActionForEachSwitchThatCanBeTurned() throws {
        let fakes = FakeWindowLinks()
        try withWindows(showing: Self.localOnly, terminals: fakes.terminals, links: fakes.links) { windows, _ in
            let request = AppWindowRequest()
            let store = windows.store(for: request)
            let hosted = HostedWindow(AppWindowView(id: request.id, store: store, windows: windows), size: NSSize(width: 1000, height: 700))
            defer { hosted.close() }
            let selector = "header-environment-selector"
            @MainActor func waitForActions(_ names: Set<String>, line: UInt = #line) {
                var actions: Set<String>?
                eventually("the selector's actions are \(actions ?? []), not \(names)", line: line) {
                    hosted.root.layoutSubtreeIfNeeded()
                    let custom = hosted.element(selector)?.object.value(forKey: "accessibilityCustomActions") as? [NSAccessibilityCustomAction]
                    actions = custom.map { Set($0.map(\.name)) }
                    return actions == names
                }
            }
            waitForActions(["Show Home"])
            XCTAssertTrue(hosted.perform("Show Home", on: selector))
            XCTAssertEqual(store.environmentsToShow, [nil, Self.home])
            XCTAssertEqual(store.environmentMenu.map(\.isShown), [true, true], "the action turned another switch than the menu's")
            waitForActions(["Hide Local", "Hide Home"])
            XCTAssertTrue(hosted.perform("Hide Local", on: selector))
            XCTAssertEqual(store.environmentsToShow, [Self.home])
            waitForActions(["Show Local"])
        }
    }

    @MainActor func testExistingRemoteIsFocusedAndFocusedCommandsFollowItsWorkspace() throws {
        try withWindows { windows, _ in
            let localRequest = AppWindowRequest()
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let local = windows.store(for: localRequest)
            let remote = windows.store(for: remoteRequest)
            let localWindow = FocusWindow()
            let remoteWindow = FocusWindow()
            windows.register(localWindow, for: localRequest.id)
            windows.register(remoteWindow, for: remoteRequest.id)
            localWindow.makeKeyAndOrderFront(nil)
            XCTAssertTrue(windows.focusedStore === local)
            remoteWindow.makeKeyAndOrderFront(nil)
            XCTAssertTrue(windows.focusedStore === remote)
            XCTAssertEqual(defaults.string(forKey: "selectedEnvironment"), "Home")
            let wasVisible = remote.sidebarVisible
            windows.focusedStore?.toggleSidebar()
            XCTAssertEqual(remote.sidebarVisible, !wasVisible)
            XCTAssertNotEqual(local.sidebarVisible, remote.sidebarVisible)
        }
    }

    @MainActor func testTheViewMenusShowPanesCheckFollowsTheFocusedAppWindow() throws {
        try withWindows { windows, _ in
            let localRequest = AppWindowRequest()
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let local = windows.store(for: localRequest)
            let remote = windows.store(for: remoteRequest)
            let localWindow = FocusWindow()
            let remoteWindow = FocusWindow()
            windows.register(localWindow, for: localRequest.id)
            windows.register(remoteWindow, for: remoteRequest.id)
            let mainMenu = MainMenu(windows: windows)
            let view = try XCTUnwrap(mainMenu.menu.item(withTitle: "View")?.submenu)
            // The View menu fills again each time it opens, as AppKit asks its delegate.
            func showPanes() throws -> NSMenuItem {
                mainMenu.menuNeedsUpdate(view)
                return try XCTUnwrap(view.item(withTitle: "Show Panes"))
            }
            remoteWindow.makeKeyAndOrderFront(nil)
            XCTAssertTrue(windows.focusedStore === remote)
            XCTAssertEqual(try showPanes().state, .off, "Show Panes is checked before it is chosen")
            view.performActionForItem(at: view.index(of: try showPanes()))
            XCTAssertTrue(remote.panesVisible)
            XCTAssertFalse(local.panesVisible, "Show Panes in the Remote App Window showed the Local App Window's Panes")
            XCTAssertEqual(try showPanes().state, .on, "Show Panes is not checked after it is chosen")
            localWindow.makeKeyAndOrderFront(nil)
            XCTAssertEqual(try showPanes().state, .off, "Show Panes stays checked after the Local App Window takes focus")
            remoteWindow.makeKeyAndOrderFront(nil)
            XCTAssertEqual(try showPanes().state, .on)
        }
    }

    @MainActor func testANewAppWindowRemembersTheRailButNotThePeek() throws {
        try withWindows { windows, _ in
            let first = windows.store(for: AppWindowRequest())
            XCTAssertFalse(first.sidebarRail)
            first.perform(.toggleSidebarRail)
            first.perform(.peekSidebar)
            XCTAssertEqual(first.sidebarPeek, .pinned)
            let second = windows.store(for: AppWindowRequest())
            XCTAssertTrue(second.sidebarRailShown)
            XCTAssertEqual(second.sidebarPeek, .closed)
            second.perform(.toggleSidebarRail)
            XCTAssertTrue(first.sidebarRailShown)
            XCTAssertFalse(second.sidebarRailShown)
        }
    }

    @MainActor func testAConnectingHostShowsTheRailOfTheChosenModeBeforeItSendsItsFirstCard() throws {
        try withWindows { windows, path in
            defaults.set(true, forKey: "sidebarRailTopics")
            defaults.set(false, forKey: "sidebarRailSessions")
            defaults.set(SidebarMode.sessions.rawValue, forKey: "sidebarWorkView")
            let remote = windows.store(for: AppWindowRequest(environmentName: "Home"))
            XCTAssertEqual(remote.shownSidebarMode, .sessions)
            XCTAssertFalse(remote.sidebarRailShown)
            try (Self.config + "\nsidebar:\n  sessions: false\n").write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            let board = windows.store(for: AppWindowRequest(environmentName: "Home"))
            XCTAssertEqual(board.shownSidebarMode, .board)
            XCTAssertEqual(board.board.mode, .board)
            XCTAssertTrue(board.sidebarRailShown)
            XCTAssertFalse(board.palette.commands.contains(.newTopic))
        }
    }

    @MainActor func testSidebarModeSwitchFlipsTheShownModeShowsAHiddenSidebarAndExplainsARemoteAppWindow() throws {
        try withWindows { windows, _ in
            let local = windows.store(for: AppWindowRequest())
            local.sidebarMode = .board
            local.sidebarVisible = true
            XCTAssertNil(local.sidebarModeSwitchRefusal)
            XCTAssertEqual(local.sidebarModeSwitchTitle, "Switch to Sessions")
            local.perform(.toggleSidebarMode)
            XCTAssertEqual(local.shownSidebarMode, .sessions)
            XCTAssertEqual(local.sidebarModeSwitchTitle, "Switch to Board")
            XCTAssertTrue(local.sidebarVisible)
            local.sidebarVisible = false
            local.perform(.toggleSidebarMode)
            XCTAssertEqual(local.shownSidebarMode, .board)
            XCTAssertTrue(local.sidebarShown, "the switch shows a hidden Sidebar in the other mode")
            XCTAssertNil(local.pills.shown)

            let remote = windows.store(for: AppWindowRequest(environmentName: "Home"))
            XCTAssertEqual(remote.shownSidebarMode, .board)
            XCTAssertNotNil(remote.sidebarModeSwitchRefusal)
            remote.perform(.toggleSidebarMode)
            XCTAssertEqual(remote.shownSidebarMode, .board)
            let pill = try XCTUnwrap(remote.pills.shown)
            XCTAssertEqual(pill.kind, .explanation)
            XCTAssertEqual(pill.value, remote.sidebarModeSwitchRefusal)
        }
    }

    @MainActor func testNewAppWindowFromRemoteAlwaysOpensFreshLocalWindows() throws {
        try withWindows { windows, _ in
            let remote = windows.store(for: AppWindowRequest(environmentName: "Home"))
            var opened: [AppWindowRequest] = []
            windows.openWindow = { opened.append($0) }
            remote.ghosttyNewWindow()
            remote.ghosttyNewWindow()
            XCTAssertEqual(opened.count, 2)
            XCTAssertNotEqual(opened[0].id, opened[1].id)
            XCTAssertTrue(opened.allSatisfy { $0.environmentName == nil })
            XCTAssertEqual(remote.environmentName, "Home")
        }
    }

    @MainActor func testClosingOneWindowDoesNotRetireAnotherAndItsSwitchesStop() throws {
        try withWindows { windows, _ in
            let localRequest = AppWindowRequest()
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let local = windows.store(for: localRequest)
            let remote = windows.store(for: remoteRequest)
            let remoteWindow = FocusWindow()
            windows.register(remoteWindow, for: remoteRequest.id)
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: remoteWindow)
            let kept = ShownEnvironmentNames(defaults: defaults, remembered: nil)
            let shown = remote.environmentsToShow
            remote.toggleShown("Home")
            // The App Windows refuse the switch too, whatever the closed store passes on.
            remote.onToggleShown?("Home")
            XCTAssertEqual(remote.environmentsToShow, shown, "Closed workspaces must stop accepting actions")
            XCTAssertEqual(local.environmentsToShow?.count, 2)
            XCTAssertEqual(ShownEnvironmentNames(defaults: defaults, remembered: nil), kept)
            local.toggleShown("Home")
            XCTAssertEqual(local.environmentsToShow, [nil])
            XCTAssertTrue(local === windows.store(for: localRequest))
        }
    }

    /// A Config reload alone reaches every App Window, through the observers of its own views: the test tells neither the
    /// App Windows nor their stores of the change. Each resolves its own switches: the first shows Home and Office, the
    /// second Local and Office.
    @MainActor func testAConfigEditReachesEveryAppWindowThroughItsOwnObservers() throws {
        let home = Self.home
        let office = RemoteEnvironment(name: "Office", host: "office.example", username: "test")
        let movedHome = RemoteEnvironment(name: "Home", host: "home2.example", username: "test")
        let movedOffice = RemoteEnvironment(name: "Office", host: "office2.example", username: "test")
        let fakes = FakeWindowLinks()
        try withWindows(showing: nil,
                        config: Self.config(of: [home, office]), terminals: fakes.terminals, links: fakes.links) { windows, path in
            let requests = [AppWindowRequest(environmentName: "Home", shown: ShownEnvironmentNames(showsLocal: false, remotes: ["Home", "Office"])),
                            AppWindowRequest(environmentName: "Office", shown: ShownEnvironmentNames(showsLocal: true, remotes: ["Office"]))]
            let stores = requests.map(windows.store(for:))
            let hosted = zip(requests, stores).map { request, store in
                HostedWindow(AppWindowView(id: request.id, store: store, windows: windows), size: NSSize(width: 1000, height: 700))
            }
            defer { hosted.forEach { $0.close() } }

            @MainActor func reload(_ environments: [RemoteEnvironment]) throws {
                try Self.config(of: environments).write(toFile: path, atomically: true, encoding: .utf8)
                windows.configStore.reload()
            }
            /// Waits until each App Window shows its own of `shown`, with its Location on that of `locations`, each through
            /// a link of its own made for that Environment, and until every other link made for them is retired.
            @MainActor func waitUntilShown(_ shown: [[RemoteEnvironment?]], locations: [RemoteEnvironment?], _ step: String,
                                           line: UInt = #line) throws {
                for (index, store) in stores.enumerated() {
                    let window = requests[index].id, shown = shown[index]
                    let isShown = eventually("", fail: ignoreTheTimeout) {
                        hosted.forEach { $0.root.layoutSubtreeIfNeeded() }
                        // A Location's new link connects once the old one is retired. Before that, the store drops it.
                        return store.activeEnvironment == locations[index] && store.environmentsToShow == shown
                            && fakes.live(in: window).allSatisfy(\.isConnected)
                            && Set(fakes.live(in: window).map(ObjectIdentifier.init)) == Set(Self.used(by: store).map { ObjectIdentifier($0.link) })
                    }
                    // The next step starts from this one, so the test ends here.
                    guard isShown else { throw NotShown(description: "\(step): App Window \(index) is \(fakes.state(of: store, window))") }
                    let used = Self.used(by: store)
                    XCTAssertEqual(used.count, shown.count, step, line: line)
                    XCTAssertTrue(shown.allSatisfy { environment in used.contains { $0.environment == environment } }, step, line: line)
                    for (environment, link) in used {
                        let made = fakes.made.filter { $0.link === link }
                        XCTAssertEqual(made.map(\.window), [window], "\(step): a link of another App Window", line: line)
                        XCTAssertEqual(made.map(\.environment), [environment], "\(step): a link to another target", line: line)
                    }
                }
            }
            /// The links that the App Windows `shownIn` use for `environment`, which must be shown there.
            @MainActor func links(to environment: RemoteEnvironment, shownIn windows: [Int]) throws -> [FakeEnvironmentLink] {
                try windows.map { stores[$0] }.map { try XCTUnwrap(Self.used(by: $0).first { $0.environment == environment }?.link as? FakeEnvironmentLink) }
            }
            @MainActor func assertReplaced(_ old: [FakeEnvironmentLink], by new: [FakeEnvironmentLink], line: UInt = #line) {
                for (old, new) in zip(old, new) {
                    XCTAssertTrue(old.isRetired, line: line)
                    XCTAssertFalse(new.isRetired, line: line)
                    XCTAssertFalse(old === new, line: line)
                }
            }

            try waitUntilShown([[home, office], [nil, office]], locations: [home, office], "start")
            let firstHome = try links(to: home, shownIn: [0])

            try reload([office])
            try waitUntilShown([[office], [nil, office]], locations: [office, office], "Home removed")
            XCTAssertTrue(firstHome.allSatisfy(\.isRetired))

            try reload([home, office])
            try waitUntilShown([[home, office], [nil, office]], locations: [office, office], "Home back")
            let secondHome = try links(to: home, shownIn: [0])
            assertReplaced(firstHome, by: secondHome)

            // Home is shown beside the Location.
            try reload([movedHome, office])
            try waitUntilShown([[movedHome, office], [nil, office]], locations: [office, office], "Home's address changed")
            assertReplaced(secondHome, by: try links(to: movedHome, shownIn: [0]))

            // Office is the Location.
            let firstOffice = try links(to: office, shownIn: [0, 1])
            try reload([movedHome, movedOffice])
            try waitUntilShown([[movedHome, movedOffice], [nil, movedOffice]], locations: [movedOffice, movedOffice], "Office's address changed")
            assertReplaced(firstOffice, by: try links(to: movedOffice, shownIn: [0, 1]))

            try reload([])
            try waitUntilShown([[nil], [nil]], locations: [nil, nil], "no Remote Environment left")
            XCTAssertEqual(stores.map { $0.environmentMenu.map(\.title) }, [["Local: Live"], ["Local: Live"]])

            // Each App Window has its own choice back, also after it fell back to Local.
            try reload([movedHome, movedOffice])
            try waitUntilShown([[movedHome, movedOffice], [nil, movedOffice]], locations: [movedHome, nil], "both back")
            XCTAssertFalse(fakes.made.contains { $0.window == requests[1].id && $0.environment?.name == "Home" },
                           "the App Window that does not show Home made a link to it")
        }
    }

    /// The link that `store` uses for each Environment it shows, nil for Local.
    @MainActor private static func used(by store: WorkspaceStore) -> [(environment: RemoteEnvironment?, link: any EnvironmentLink)] {
        [(store.activeEnvironment, store.link)] + store.shownEnvironments.map { ($0.environment, $0.link) }
    }

    private static func config(of environments: [RemoteEnvironment]) -> String {
        guard !environments.isEmpty else { return "remote_environments: []\n" }
        return "remote_environments:\n" + environments.map {
            "  - name: \($0.name)\n    host: \($0.host)\n    username: \($0.username)\n"
        }.joined()
    }

    @MainActor func testMacOSUrlTargetsLocalEvenWhenRemoteIsFocused() throws {
        try withWindows { windows, _ in
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let remote = windows.store(for: remoteRequest)
            let remoteWindow = FocusWindow()
            windows.register(remoteWindow, for: remoteRequest.id)
            remoteWindow.makeKeyAndOrderFront(nil)
            var opened: [AppWindowRequest] = []
            windows.openWindow = { opened.append($0) }
            windows.handle(try XCTUnwrap(URL(string: "muxify://open?window=@1&url=https://example.com")))
            let localRequest = try XCTUnwrap(opened.first)
            XCTAssertNil(localRequest.environmentName)
            XCTAssertEqual(windows.store(for: localRequest).browser(for: "@1").stored.tabURLs, ["https://example.com"])
            XCTAssertTrue(remote.browser(for: "@1").tabs.isEmpty)
        }
    }

    @MainActor func testBrowserViewsAreIndependentAndOnlyChangedStateIsFlushed() throws {
        try withWindows { windows, _ in
            let first = windows.store(for: AppWindowRequest())
            let second = windows.store(for: AppWindowRequest())
            let firstBrowser = first.browser(for: "@1")
            let secondBrowser = second.browser(for: "@1")
            XCTAssertFalse(firstBrowser === secondBrowser)
            XCTAssertTrue(first.pendingBrowserCommands.isEmpty)
            XCTAssertTrue(second.pendingBrowserCommands.isEmpty)
            firstBrowser.newTab()
            XCTAssertEqual(first.pendingBrowserCommands, [firstBrowser.viewCommand])
            XCTAssertTrue(second.pendingBrowserCommands.isEmpty)
        }
    }

    @MainActor func testBrowserURLCopiesShowTheSharedPillOnlyInTheirOwnAppWindow() throws {
        try withWindows { windows, _ in
            let first = windows.store(for: AppWindowRequest())
            let second = windows.store(for: AppWindowRequest())
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            let browser = first.browser(for: "@1")
            let firstURL = "https://example.com/path"
            browser.open(try XCTUnwrap(URL(string: firstURL)))

            try XCTUnwrap(browser.activeTab).copyURL(to: pasteboard)

            let confirmation = try XCTUnwrap(first.pills.shown)
            XCTAssertEqual(confirmation.kind, .confirmation)
            XCTAssertEqual(confirmation.title, "Copied URL")
            XCTAssertEqual(confirmation.value, firstURL)
            XCTAssertNil(second.pills.shown)
            XCTAssertFalse(first.palette.isOpen, "Showing the pill must not open the palette")

            browser.newTab()
            let secondURL = "https://example.org/another"
            try XCTUnwrap(browser.activeTab).load(try XCTUnwrap(URL(string: secondURL)))
            try XCTUnwrap(browser.activeTab).copyURL(to: pasteboard)

            let replacement = try XCTUnwrap(first.pills.shown)
            XCTAssertEqual(replacement.value, secondURL)
            XCTAssertNotEqual(replacement.id, confirmation.id, "Every copy should replay the pill's animation")
            XCTAssertEqual(pasteboard.string(forType: .string), secondURL)
            XCTAssertNil(second.pills.shown)
        }
    }

    @MainActor func testOnlyOneWindowPerEnvironmentConsumesBrowserRequests() throws {
        try withWindows { windows, _ in
            let firstRequest = AppWindowRequest()
            let secondRequest = AppWindowRequest()
            let first = windows.store(for: firstRequest)
            let second = windows.store(for: secondRequest)
            let remote = windows.store(for: AppWindowRequest(environmentName: "Home"))
            XCTAssertEqual(first.shouldConsumeOpenRequests?(), false)
            XCTAssertEqual(second.shouldConsumeOpenRequests?(), true)
            XCTAssertEqual(remote.shouldConsumeOpenRequests?(), true)
            let native = FocusWindow()
            windows.register(native, for: firstRequest.id)
            native.makeKeyAndOrderFront(nil)
            XCTAssertEqual(first.shouldConsumeOpenRequests?(), true)
            XCTAssertEqual(second.shouldConsumeOpenRequests?(), false)
            XCTAssertEqual(remote.shouldConsumeOpenRequests?(), true)
        }
    }

    @MainActor func testShutdownRejectsNewWindowsAndCompletesAsynchronously() throws {
        try withWindows { windows, _ in
            let request = AppWindowRequest()
            let store = windows.store(for: request)
            _ = windows.store(for: AppWindowRequest(environmentName: "Home"))
            windows.register(FocusWindow(), for: request.id)
            windows.openWindow = { _ in XCTFail("Do not open windows during quit") }
            let finished = expectation(description: "all window cleanup finished")
            var returned = false
            windows.shutdown {
                XCTAssertTrue(returned)
                XCTAssertTrue(Thread.isMainThread)
                finished.fulfill()
            }
            returned = true
            windows.newWindow()
            // Past the store, which refuses the switch while it shuts down.
            store.onToggleShown?("Home")
            XCTAssertEqual(store.environmentsToShow, [nil, Self.home], "a switch during quit changes nothing")
            wait(for: [finished], timeout: 3)
            XCTAssertEqual(ShownEnvironmentNames(defaults: defaults, remembered: nil), Self.localAndHome)
        }
    }

    @MainActor func testKeybindingsUseOnlyTheOriginatingNativeWindowAndApplyLiveOverrides() throws {
        try withWindows { windows, path in
            let first = windows.store(for: AppWindowRequest())
            let second = windows.store(for: AppWindowRequest(environmentName: "Home"))
            let native = FocusWindow()
            native.contentView = first.terminalHost
            defer { native.contentView = nil }
            var opened: [AppWindowRequest] = []
            windows.openWindow = { opened.append($0) }
            let commandN = try keyEvent(window: native, flags: .command)
            let commandShiftN = try keyEvent(window: native, flags: [.command, .shift])
            XCTAssertTrue(second.handleKeyEvent(commandShiftN) === commandShiftN)
            XCTAssertNil(first.handleKeyEvent(commandShiftN))
            XCTAssertEqual(opened.count, 1)
            XCTAssertNil(opened.first?.environmentName)

            try (Self.config + "\nkeybindings:\n  new_topic: []\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertNil(first.handleKeyEvent(commandN), "Do not leak Cmd+N through to Ghostty's New Window")
            XCTAssertEqual(opened.count, 1)

            try (Self.config + "\nkeybindings:\n  new_app_window: cmd+n\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertNil(first.handleKeyEvent(try again(commandN)))
            XCTAssertEqual(opened.count, 2)

            try (Self.config + "\nkeybindings:\n  new_app_window: []\n  toggle_sidebar: cmd+shift+n\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            let wasVisible = first.sidebarVisible
            XCTAssertNil(first.handleKeyEvent(try again(commandShiftN)))
            XCTAssertEqual(first.sidebarVisible, !wasVisible)
            XCTAssertEqual(opened.count, 2)
        }
    }

    @MainActor func testHintInputBelongsToItsNativeWindowAndConfiguredKeysActBeforeDelay() throws {
        try withWindows { windows, path in
            try (Self.config + "\nkeybindings:\n  toggle_sidebar: ctrl+1\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            let first = windows.store(for: AppWindowRequest())
            let second = windows.store(for: AppWindowRequest())
            let native = FocusWindow()
            native.contentView = first.terminalHost
            defer { native.contentView = nil }
            let held = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .control,
                timestamp: 0, windowNumber: native.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59))
            let beforeHold = first.sidebarVisible
            XCTAssertTrue(first.handleKeyEvent(held) === held)
            XCTAssertTrue(second.handleKeyEvent(held) === held)
            XCTAssertEqual(first.sidebarVisible, beforeHold)
            XCTAssertFalse(native.isKeyWindow)
            // Wait for the hold delay to pass rather than for a fixed time: a busy
            // CI runner can wake the delay's timer late.
            eventually("the hold never showed Hints") { first.hintHold.visibleModifiers != nil }
            // absence: the other App Window shows no Hints for the event once the hold's delay has passed.
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(first.hintHold.visibleModifiers, .control, "Only the event's App Window shows Hints")
            XCTAssertNil(second.hintHold.visibleModifiers)
            let release = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [],
                timestamp: 1, windowNumber: native.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59))
            _ = first.handleKeyEvent(release)
            _ = first.handleKeyEvent(held)
            let visible = first.sidebarVisible
            let key = try keyEvent(window: native, flags: .control, characters: "1", keyCode: 18)
            XCTAssertTrue(second.handleKeyEvent(key) === key)
            XCTAssertNil(first.handleKeyEvent(key))
            XCTAssertEqual(first.sidebarVisible, !visible)
            XCTAssertNil(first.hintHold.visibleModifiers)
        }
    }

    @MainActor func testPaletteBindingPrecedesTheSameConfiguredAppShortcut() throws {
        try withWindows { windows, path in
            try (Self.config + "\nkeybindings:\n  toggle_sidebar: ctrl+1\n  command_palette:\n    select_next: ctrl+1\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            let store = windows.store(for: AppWindowRequest())
            let native = FocusWindow()
            native.contentView = store.terminalHost
            defer { native.contentView = nil }
            let editor = NSTextView(frame: native.contentView!.bounds)
            editor.isFieldEditor = true
            store.terminalHost.addSubview(editor)
            XCTAssertTrue(native.makeFirstResponder(editor))
            store.palette.toggle(try XCTUnwrap(store.config.commandPalettes.first))
            let visible = store.sidebarVisible
            let key = try keyEvent(window: native, flags: .control, characters: "1", keyCode: 18)
            XCTAssertNil(store.handleKeyEvent(key))
            XCTAssertTrue(store.palette.isOpen)
            XCTAssertEqual(store.sidebarVisible, visible)
        }
    }

    @MainActor func testFocusTerminalKeybindingRoutesOnlyItsWindowAndAppliesLiveOverrides() throws {
        try withWindows { windows, path in
            let first = windows.store(for: AppWindowRequest())
            let second = windows.store(for: AppWindowRequest(environmentName: "Home"))
            let native = FocusWindow()
            native.contentView = first.terminalHost
            defer { native.contentView = nil }
            // A text responder represents Browser/address-bar focus, without
            // starting Ghostty, WebKit or a tmux connection.
            let text = NSTextView(frame: native.contentView!.bounds)
            first.terminalHost.addSubview(text)
            XCTAssertTrue(native.makeFirstResponder(text))
            let controlBackquote = try keyEvent(window: native, flags: .control, characters: "`", keyCode: 0x32)
            XCTAssertTrue(second.handleKeyEvent(controlBackquote) === controlBackquote)
            XCTAssertNil(first.handleKeyEvent(controlBackquote))
            let commandBackquote = try keyEvent(window: native, flags: .command, characters: "`", keyCode: 0x32)
            let reverseCycle = try keyEvent(window: native, flags: [.command, .shift], characters: "~", keyCode: 0x32)
            XCTAssertTrue(first.handleKeyEvent(commandBackquote) === commandBackquote)
            XCTAssertTrue(first.handleKeyEvent(reverseCycle) === reverseCycle)

            try (Self.config + "\nkeybindings:\n  focus_terminal: [ctrl+cmd+t, cmd+backquote]\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            let controlBackquoteAgain = try again(controlBackquote)
            XCTAssertTrue(first.handleKeyEvent(controlBackquoteAgain) === controlBackquoteAgain)
            let remapped = try keyEvent(window: native, flags: [.control, .command], characters: "t", keyCode: 0x11)
            XCTAssertNil(first.handleKeyEvent(remapped))
            XCTAssertNil(first.handleKeyEvent(try again(commandBackquote)), "An explicit binding may reclaim the old shortcut")

            try (Self.config + "\nkeybindings:\n  focus_terminal: []\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            for event in try [controlBackquote, commandBackquote, reverseCycle, remapped].map(again) {
                XCTAssertTrue(first.handleKeyEvent(event) === event, "No hardcoded fallback after disabling")
            }
        }
    }

    @MainActor func testInterfaceFontSizeReloadIsSharedAndDoesNotChangeWindowState() throws {
        try withWindows { windows, path in
            let localRequest = AppWindowRequest()
            let remoteRequest = AppWindowRequest(environmentName: "Home")
            let local = windows.store(for: localRequest)
            let remote = windows.store(for: remoteRequest)
            local.sessionsVisible = false
            remote.agentsVisible = false
            let localState = (local.selectedWindowID, local.sidebarVisible, local.sessionsVisible, local.agentsVisible)
            let remoteState = (remote.selectedWindowID, remote.sidebarVisible, remote.sessionsVisible, remote.agentsVisible)
            let expansion = defaults.object(forKey: "expandedSessions") as? [String]
            // The Sidebar view keeps its split in `@AppStorage`, which reads UserDefaults.standard.
            let split = UserDefaults.standard.object(forKey: "sidebarAgentsFraction") as? Double

            try (Self.config + "\nui:\n  font_size: 18\n  sidebar:\n    font_family: system\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertEqual(windows.configStore.config.interfaceFontSize, InterfaceFontSize(18))
            XCTAssertEqual(local.config.interfaceFontSize, InterfaceFontSize(18))
            XCTAssertEqual(remote.config.interfaceFontSize, InterfaceFontSize(18), "a remote without its own Config uses the local one")
            XCTAssertTrue(local === windows.store(for: localRequest))
            XCTAssertTrue(remote === windows.store(for: remoteRequest))
            XCTAssertEqual(local.selectedWindowID, localState.0)
            XCTAssertEqual(local.sidebarVisible, localState.1)
            XCTAssertEqual(local.sessionsVisible, localState.2)
            XCTAssertEqual(local.agentsVisible, localState.3)
            XCTAssertEqual(remote.selectedWindowID, remoteState.0)
            XCTAssertEqual(remote.sidebarVisible, remoteState.1)
            XCTAssertEqual(remote.sessionsVisible, remoteState.2)
            XCTAssertEqual(remote.agentsVisible, remoteState.3)
            XCTAssertEqual(remote.environmentName, "Home")
            XCTAssertEqual(defaults.object(forKey: "expandedSessions") as? [String], expansion)
            XCTAssertEqual(UserDefaults.standard.object(forKey: "sidebarAgentsFraction") as? Double, split)

            // The removed key changes no size, and the Config problems banner names its line.
            try (Self.config + "\nui:\n  font_size: 18\n  sidebar:\n    font_size: 14\n").write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertEqual(windows.configStore.config.interfaceFontSize, InterfaceFontSize(18))
            XCTAssertEqual(local.config.interfaceFontSize, InterfaceFontSize(18))
            XCTAssertEqual(windows.configStore.problems.map { "\($0.line): \($0.message)" },
                           ["8: ui.sidebar.font_size is gone: use ui.font_size"])
            XCTAssertEqual(windows.configStore.problems.map(\.path), [path])
            XCTAssertFalse(windows.configStore.problemsDismissed)

            try (Self.config + "\nui: [").write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertEqual(windows.configStore.config.interfaceFontSize, InterfaceFontSize(18))
            XCTAssertEqual(windows.configStore.problems.count, 1)
            try Self.config.write(toFile: path, atomically: true, encoding: .utf8)
            windows.configStore.reload()
            XCTAssertEqual(windows.configStore.config.interfaceFontSize, InterfaceFontSize(12))
            XCTAssertEqual(local.config.interfaceFontSize, InterfaceFontSize(12))
            XCTAssertEqual(windows.configStore.problems, [])
        }
    }

    /// Another press of the same key. A press is always a new `NSEvent`: the key monitor skips one that it has seen.
    @MainActor private func again(_ event: NSEvent) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: event.type, location: .zero, modifierFlags: event.modifierFlags,
                                      timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                      characters: event.characters ?? "", charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                      isARepeat: false, keyCode: event.keyCode))
    }

    @MainActor private func keyEvent(window: NSWindow, flags: NSEvent.ModifierFlags,
                                    characters: String = "n", keyCode: UInt16 = 0x2D) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    }

    /// App Windows on a Config with the Remote Environment Home. With `showing`, this Mac shows those Environments, nil
    /// for Local; else it keeps no show switch yet. `remembering` is the Environment that was focused last.
    @MainActor private func withWindows(showing shown: ShownEnvironmentNames? = localAndHome,
                                        remembering remembered: String? = nil, config: String = AppWindowsTests.config, terminals: Terminals = .ghostty,
                                        links: @escaping @MainActor (UUID) -> AppWindowLinks = { _ in .app() },
                                        _ body: (AppWindows, String) throws -> Void) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-window-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.yaml").path
        try config.write(toFile: path, atomically: true, encoding: .utf8)
        defaults = isolatedDefaults()
        shown?.save(to: defaults)
        defaults.set(remembered, forKey: "selectedEnvironment")
        let windows = AppWindows(configStore: ConfigStore(path: path), defaults: defaults, visitStore: isolatedVisits(),
                                 terminals: terminals, links: links)
        defer {
            let finished = expectation(description: "fixture window cleanup")
            windows.shutdown { finished.fulfill() }
            wait(for: [finished], timeout: 3)
        }
        try body(windows, path)
    }

    /// An App Window does not show what the Config says.
    private struct NotShown: Error, CustomStringConvertible {
        let description: String
    }

    /// Fake links for hosted App Windows, made as the app makes the real ones: each request for a link makes a new one, on
    /// a tmux server in memory of its own, and none is handed out twice.
    @MainActor private final class FakeWindowLinks {
        struct Made {
            let window: UUID
            let environment: RemoteEnvironment?
            let link: FakeEnvironmentLink
        }
        /// Every link asked for, in order.
        private(set) var made: [Made] = []
        /// Finds the server of a Terminal's attach: each link has a server name of its own here.
        private let servers = FakeServers()

        var terminals: Terminals {
            Terminals(theme: { nil }, failure: { nil }, make: { [servers] in servers.terminal($0, otherwise: FakeTmux()) })
        }

        func links(for window: UUID) -> AppWindowLinks {
            AppWindowLinks { self.make($0, for: window) }
        }

        private func make(_ environment: RemoteEnvironment?, for window: UUID) -> FakeEnvironmentLink {
            let tmux = FakeTmux()
            _ = tmux.newSession("work")
            let link: FakeEnvironmentLink = environment == nil ? .local(tmux: tmux) : .host(tmux: tmux)
            let server = "link-\(made.count)"
            link.server = server
            servers.tmux[server] = tmux
            servers.links[server] = link
            made.append(Made(window: window, environment: environment, link: link))
            return link
        }

        /// The links of the App Window that are not retired.
        func live(in window: UUID) -> [FakeEnvironmentLink] {
            made.filter { $0.window == window && !$0.link.isRetired }.map(\.link)
        }

        /// What a failed wait says of an App Window.
        func state(of store: WorkspaceStore, _ window: UUID) -> String {
            "on \(store.environmentName), shows \((store.environmentsToShow ?? []).map { $0?.host ?? "Local" }), links "
                + made.filter { $0.window == window }.map { "\($0.environment?.host ?? "Local")\($0.link.isRetired ? " retired" : "")" }.joined(separator: ", ")
        }
    }

    /// Records native focus and invalidations of the restore state, without showing UI or starting any terminals.
    private final class FocusWindow: NSWindow {
        var focusRequests = 0
        var invalidations = 0
        init() {
            super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
            isReleasedWhenClosed = false
        }
        override func invalidateRestorableState() {
            super.invalidateRestorableState()
            invalidations += 1
        }
        override func makeKeyAndOrderFront(_ sender: Any?) {
            focusRequests += 1
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: self)
        }
    }
}
