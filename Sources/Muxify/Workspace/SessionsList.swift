import Foundation
import MuxifyCore

/// A Session of another shown Environment in the Sidebar's Sessions mode (ADR 0143). Its card stays closed, and a press
/// goes there in this App Window (ADR 0142).
struct EnvironmentSession: Equatable, Identifiable {
    let environment: CardEnvironment
    /// The Session's tmux id on its Environment's server.
    let session: String
    let name: String
    let windowCount: Int
    let hasBell: Bool

    /// A tmux id is unique only on its server, so the id names the Environment too.
    var id: String { "environment-session-" + environment.name + "-" + session }
}

/// A card of the Sidebar's Sessions mode.
enum SessionsListItem: Equatable, Identifiable {
    /// A Session of the Location's Environment: its card opens and lists its Windows.
    case session(SessionGroup)
    case environmentSession(EnvironmentSession)

    var id: String {
        switch self {
        case .session(let session): session.id
        case .environmentSession(let session): session.id
        }
    }

    /// Where its card key and a Session step go.
    var quickSwitchTarget: QuickSwitchTarget {
        switch self {
        case .session(let session): .session(session.id)
        case .environmentSession(let session): .environmentSession(session.id)
        }
    }
}

extension SessionGroup {
    /// The Sessions of `windows`, which tmux lists Session by Session, in that order.
    static func groups(of windows: [TmuxWindow]) -> [SessionGroup] {
        var groups: [SessionGroup] = []
        for window in windows {
            if let last = groups.indices.last, groups[last].id == window.sessionID {
                groups[last].windows.append(window)
            } else {
                groups.append(SessionGroup(id: window.sessionID, name: window.sessionName, windows: [window]))
            }
        }
        return groups
    }
}

/// The Sessions of every shown Environment as one list, by activity, in an order that stays while the list is on
/// screen (ADR 0143, `OneSessionList`).
enum SessionsList {
    /// One shown Environment's Sessions.
    struct Part {
        let environment: CardEnvironment
        /// Its place in the Environment menu: Local first.
        let rank: Int
        let sessions: [SessionGroup]
        /// The Location's Environment, whose Sessions are `session` items.
        let isOwn: Bool
        /// It has not listed its Sessions yet since it was shown or visited. Its Sessions keep their places meanwhile,
        /// so a visit does not move them.
        let awaitsSessions: Bool
    }

    /// The list, in the order `frozen` keeps, which it updates to the list it gives. While an Environment awaits its
    /// Sessions, the order stays as it was.
    static func build(_ parts: [Part], frozen: inout OneSessionList.Frozen?) -> [SessionsListItem] {
        var items: [String: SessionsListItem] = [:]
        let entries = parts.flatMap { part in
            part.sessions.map { session in
                let entry = OneSessionList.Entry(environment: part.environment.name, rank: part.rank, session: session.id,
                                                 name: session.name, activity: session.windows.first?.sessionActivity ?? 0)
                items[entry.key] = part.isOwn ? .session(session) : .environmentSession(EnvironmentSession(
                    environment: part.environment, session: session.id, name: session.name, windowCount: session.windows.count,
                    hasBell: session.windows.contains(where: \.hasBell)))
                return entry
            }
        }
        if !parts.contains(where: \.awaitsSessions) { frozen = OneSessionList.freeze(frozen, entries) }
        return OneSessionList.arrange(frozen, entries).compactMap { items[$0.key] }
    }
}
