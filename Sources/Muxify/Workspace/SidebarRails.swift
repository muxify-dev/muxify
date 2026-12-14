import Foundation
import MuxifyCore

/// The View menu's Use Sidebar Rail choice for each Sidebar mode, off by default. An App Window keeps its own choices
/// and stores each change in UserDefaults, so a new App Window starts from the last ones. A mode the user has not
/// toggled yet takes the single value earlier builds stored for both modes.
struct SidebarRails {
    private let defaults: UserDefaults
    private var values: [SidebarMode: Bool] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for mode in [SidebarMode.board, .sessions] {
            values[mode] = defaults.object(forKey: Self.key(mode)) as? Bool
                ?? defaults.object(forKey: "sidebarRail") as? Bool
                ?? false
        }
    }

    subscript(mode: SidebarMode) -> Bool {
        get { values[mode] ?? false }
        set {
            values[mode] = newValue
            defaults.set(newValue, forKey: Self.key(mode))
        }
    }

    private static func key(_ mode: SidebarMode) -> String {
        "sidebarRail" + mode.rawValue
    }
}
