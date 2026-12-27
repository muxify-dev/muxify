import AppKit
import MuxifyCore

/// The menu bar, built in code (ADR 0083). The menus whose items follow state fill again as they open, and as AppKit
/// looks in them for a key equivalent, from the focused App Window's store and Config: never from the last workspace
/// to start a terminal or reconnect. The key monitor in WorkspaceStore acts on a keybind before the menu sees the key;
/// the menu shows the shortcut.
@MainActor final class MainMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let windows: AppWindows
    private var fills: [ObjectIdentifier: () -> [NSMenuItem]] = [:]
    /// The items that each fill placed last, which the next fill replaces.
    private var filled: [ObjectIdentifier: [NSMenuItem]] = [:]
    /// Placed again by each fill of the app menu; its submenu is the one macOS fills with services.
    private let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")

    private var store: WorkspaceStore? { windows.focusedStore }
    /// The focused App Window's, which may come from its Remote Environment.
    private var config: Config { store?.config ?? windows.configStore.config }

    init(windows: AppWindows) {
        self.windows = windows
        super.init()
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        add("Muxify", fill: { [unowned self] in appItems() })
        add("File", fill: { [unowned self] in menuItems(items.file) })
        add("Edit", items: [
            standard("Undo", Selector(("undo:")), "z"),
            standard("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            standard("Cut", #selector(NSText.cut(_:)), "x"),
            standard("Copy", #selector(NSText.copy(_:)), "c"),
            standard("Paste", #selector(NSText.paste(_:)), "v"),
            standard("Delete", #selector(NSText.delete(_:))),
            standard("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("View", fill: { [unowned self] in menuItems(items.view) })
        add("Browser", fill: { [unowned self] in menuItems(items.browser) })
        NSApp.windowsMenu = add("Window", items: [
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            standard("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            standard("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.helpMenu = add("Help", items: [standard("Muxify Help", #selector(NSApplication.showHelp(_:)), "?")])
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let fill = fills[ObjectIdentifier(menu)] else { return }
        // AppKit adds items of its own to some menus as they open, such as View › Enter Full Screen. They stay.
        for item in filled[ObjectIdentifier(menu)] ?? [] where item.menu === menu { menu.removeItem(item) }
        let items = fill()
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
        filled[ObjectIdentifier(menu)] = items
    }

    @discardableResult
    private func add(_ title: String, items: [NSMenuItem] = [], fill: (() -> [NSMenuItem])? = nil) -> NSMenu {
        let submenu = NSMenu(title: title)
        items.forEach(submenu.addItem)
        if let fill {
            fills[ObjectIdentifier(submenu)] = fill
            submenu.delegate = self
            menuNeedsUpdate(submenu)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
        return submenu
    }

    private func appItems() -> [NSMenuItem] {
        let store = self.store
        var items = [standard("About Muxify", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))]
        // Only a build with an updater has it (UpdateFeed).
        if let updates = UpdateModel.shared {
            items.append(item("Check for Updates…") { updates.check() })
        }
        return items + [
            .separator(),
            item("Open Config") { [windows] in
                if let store { store.openConfig() } else { windows.configStore.openInEditor() }
            },
            item("Reload Config", KeyTrigger(modifiers: [.command, .shift], key: .character(","))) { [windows] in windows.reloadConfig() },
            item("Install Extensions", enabled: store?.link.isOnThisMac != false) { ExtensionsModel.shared.update() },
            item("Install Command Line Tool") { CommandLineToolInstaller.run() },
            item("Settings…", KeyTrigger(modifiers: .command, key: .character(","))) { [windows] in windows.showSettings() },
            item("Permissions…") { [windows] in windows.showPermissions() },
            .separator(),
            services,
            .separator(),
            standard("Hide Muxify", #selector(NSApplication.hide(_:)), "h"),
            standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            standard("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            standard("Quit Muxify", #selector(NSApplication.terminate(_:)), "q"),
        ]
    }

    /// The File, View and Browser menus as the focused App Window makes them now.
    private var items: MenuBarItems {
        MenuBarItems(store: store, config: config) { [windows] in windows.newWindow() }
    }

    private func menuItems(_ items: [MenuBarItem]) -> [NSMenuItem] {
        items.map { item in
            switch item {
            case .command(let command): menuItem(command)
            case .standard(let title, let action, let key, let modifiers): standard(title, action, key, modifiers)
            case .separator: .separator()
            }
        }
    }

    /// An item of the app menu that runs `action`.
    private func item(_ title: String, _ trigger: KeyTrigger? = nil, enabled: Bool = true,
                      _ action: @escaping () -> Void) -> NSMenuItem {
        menuItem(MenuCommand(title: title, trigger: trigger, isEnabled: enabled, action: action))
    }

    /// An item that runs the command, as its menu showed it when the menu last filled.
    private func menuItem(_ command: MenuCommand) -> NSMenuItem {
        let target = MenuAction(isEnabled: command.isEnabled, action: command.action)
        let item = NSMenuItem(title: command.title, action: #selector(MenuAction.choose(_:)), keyEquivalent: "")
        item.target = target
        // An item holds its target weakly.
        item.representedObject = target
        item.state = command.isChecked ? .on : .off
        command.trigger?.show(in: item)
        return item
    }

    /// An item that sends its action to the first responder that takes it, as AppKit's own items do.
    private func standard(_ title: String, _ action: Selector, _ key: String = "",
                          _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}

/// What a filled item does, and whether it could act when its menu filled.
@MainActor private final class MenuAction: NSObject, NSMenuItemValidation {
    let isEnabled: Bool
    let action: () -> Void

    init(isEnabled: Bool, action: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.action = action
    }

    @objc func choose(_ sender: NSMenuItem) { action() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabled }
}
