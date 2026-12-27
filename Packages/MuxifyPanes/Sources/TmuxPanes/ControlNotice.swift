import Foundation
import PaneCore

/// Clients that track Topology can read the remaining lines of ControlRecord.other here.
public enum ControlNotice: Equatable, Sendable {
    case text(String)
    case sessionsChanged
    case sessionChanged(session: String, name: String)
    case sessionRenamed(session: String, name: String)
    case sessionWindowChanged(session: String, window: WindowID)
    case windowAdded(WindowID, linked: Bool)
    case windowClosed(WindowID, linked: Bool)
    case windowRenamed(WindowID, linked: Bool, name: String)
    case paneModeChanged(PaneID)
    case clientDetached(String)
    case clientSessionChanged(client: String, session: String, name: String)

    public init?(_ line: Data) {
        let text = String(decoding: line, as: UTF8.self)
        guard text.hasPrefix("%") else {
            self = .text(text)
            return
        }
        let fields = text.components(separatedBy: " ")
        if fields[0] == "%sessions-changed" {
            self = .sessionsChanged
            return
        }
        guard fields.count >= 2, !fields[1].isEmpty else { return nil }
        let id = fields[1]
        switch fields[0] {
        case "%session-changed", "%session-renamed", "%session-window-changed":
            guard fields.count >= 3, id.first == "$", id.count > 1,
                  id.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if fields[0] == "%session-window-changed" {
                guard let window = WindowID(rawValue: fields[2]) else { return nil }
                self = .sessionWindowChanged(session: id, window: window)
            } else {
                let name = fields.dropFirst(2).joined(separator: " ")
                guard !name.isEmpty else { return nil }
                self = fields[0] == "%session-changed" ? .sessionChanged(session: id, name: name)
                    : .sessionRenamed(session: id, name: name)
            }
        case "%window-add", "%unlinked-window-add", "%window-close", "%unlinked-window-close",
             "%window-renamed", "%unlinked-window-renamed":
            guard let window = WindowID(rawValue: id) else { return nil }
            let linked = fields[0].hasPrefix("%window-")
            if fields[0].hasSuffix("-add") {
                self = .windowAdded(window, linked: linked)
            } else if fields[0].hasSuffix("-close") {
                self = .windowClosed(window, linked: linked)
            } else {
                guard fields.count >= 3 else { return nil }
                self = .windowRenamed(window, linked: linked, name: fields.dropFirst(2).joined(separator: " "))
            }
        case "%pane-mode-changed":
            guard let pane = PaneID(rawValue: id) else { return nil }
            self = .paneModeChanged(pane)
        case "%client-detached": self = .clientDetached(id)
        case "%client-session-changed":
            guard fields.count >= 4 else { return nil }
            self = .clientSessionChanged(client: id, session: fields[2], name: fields.dropFirst(3).joined(separator: " "))
        default: return nil
        }
    }
}
