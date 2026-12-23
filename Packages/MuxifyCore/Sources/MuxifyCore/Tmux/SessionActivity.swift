import Foundation

/// tmux's `session_activity` of each Session, by Session id. tmux moves it each second while a Client types in a
/// Session, and on each `switch-client`. A store keeps it apart from its Windows, so that typing changes only this
/// value and what reads the Windows, such as the Board, is not built again. Only what puts Sessions in order by
/// activity reads it, through `withActivity`.
public typealias SessionActivity = [String: Int]

extension Array where Element == TmuxWindow {
    /// The Windows with no Session activity, and the activity of each of their Sessions.
    public var splitActivity: (windows: [TmuxWindow], activity: SessionActivity) {
        var activity = SessionActivity()
        let windows = map { window in
            activity[window.sessionID] = window.sessionActivity
            var window = window
            window.sessionActivity = 0
            return window
        }
        return (windows, activity)
    }

    /// The Windows with the activity of their Sessions from `activity`.
    public func withActivity(_ activity: SessionActivity) -> [TmuxWindow] {
        map { window in
            var window = window
            window.sessionActivity = activity[window.sessionID] ?? 0
            return window
        }
    }
}
