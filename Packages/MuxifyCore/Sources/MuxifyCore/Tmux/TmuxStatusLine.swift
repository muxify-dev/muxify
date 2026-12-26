import Foundation

/// What an earlier Muxify left on a tmux server to hide tmux's status line where its Terminal was: a `status off` on
/// Sessions that it marked, a hook of its own and the list of its Terminals. The Terminal is native Panes now, whose
/// control client tmux draws no status line for, so all of it goes.
public enum TmuxStatusLine {
    /// The Session option that marks a `status off` as Muxify's.
    static let marker = "@muxify_status_hidden"
    /// The global option that lists the pids of an earlier Muxify's Terminals' Clients, each between spaces.
    static let terminals = "@muxify_terminals"
    /// Muxify's own index in the arrays of these hooks.
    static let hookIndex = 77
    static let hooks = ["client-attached", "client-session-changed"]

    /// A /bin/sh script that gives each marked Session its status line back and removes the hook and the list. It
    /// changes nothing that Muxify did not set, and nothing on a second run. `tmux` is the command line of tmux with
    /// its server's arguments.
    ///
    /// `unlessATerminalIsAttached`: an older Muxify on another Mac can still show a Terminal here, whose status line
    /// stays hidden while its Client is attached.
    public static func givingBack(tmux: String, unlessATerminalIsAttached: Bool) -> String {
        let attached = """
        listed=$(\(tmux) show-option -gqv \(terminals) 2>/dev/null)
        for pid in $(\(tmux) list-clients -F '#{client_pid}' 2>/dev/null); do
            case "$listed" in *" $pid "*) exit 0 ;; esac
        done

        """
        return (unlessATerminalIsAttached ? attached : "") + """
        \(tmux) list-sessions -F '#{session_id} #{\(marker)}' 2>/dev/null | while read -r session mark; do
            [ "$mark" = 1 ] || continue
            \(tmux) set-option -u -t "$session" status
            \(tmux) set-option -u -t "$session" \(marker)
        done
        for hook in \(hooks.joined(separator: " ")); do
            if \(tmux) show-hooks -g "$hook" 2>/dev/null | grep -F "$hook[\(hookIndex)] " | grep -qF \(marker); then
                \(tmux) set-hook -gu "$hook[\(hookIndex)]"
            fi
        done
        \(tmux) set-option -gqu \(terminals) 2>/dev/null
        true
        """
    }
}
