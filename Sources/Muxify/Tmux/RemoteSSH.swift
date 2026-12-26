import Foundation
import Darwin
import MuxifyCore

/// One SSH master in the foreground, which the app or a sign-in Surface holds, and its master-only channels.
/// No helper or listening port is installed on the remote machine.
final class RemoteSSH {
    let environment: RemoteEnvironment
    let directory: URL
    let nonce: String
    private let sshExecutable: String
    private var ownsDirectory = false
    var socketPath: String { directory.appendingPathComponent("s").path }
    var markerOption: String { ClientMarker.option(nonce: nonce) }

    init(environment: RemoteEnvironment, temporaryDirectory: URL = FileManager.default.temporaryDirectory,
         sshExecutable: String = "/usr/bin/ssh") throws {
        self.environment = environment
        self.sshExecutable = sshExecutable
        nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        directory = temporaryDirectory.appendingPathComponent("mx-\(nonce.prefix(10))")
        guard directory.appendingPathComponent("s").path.utf8.count < 104 else {
            throw TmuxError.failed(status: 1, stderr: "Temporary directory path is too long for an SSH control socket")
        }
        // Exclusive creation: never reuse or later remove a directory that
        // existed before this connection, even if a random name collides.
        guard directory.path.withCString({ mkdir($0, 0o700) }) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        ownsDirectory = true
    }

    private var options: [String] {
        var args = [
            "-l", environment.username, environment.forwardAgent ? "-A" : "-a",
            "-o", "ControlPath=\(socketPath)",
            "-o", "PreferredAuthentications=publickey",
            "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no",
            "-o", "StrictHostKeyChecking=ask", "-o", "ForwardX11=no",
            "-o", "RemoteCommand=none",
            "-o", "ForkAfterAuthentication=no",
            "-o", "ClearAllForwardings=yes", "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2",
        ]
        if let port = environment.port { args += ["-p", String(port)] }
        if let key = environment.identityFile { args += ["-i", key, "-o", "IdentitiesOnly=yes"] }
        return args
    }

    func control(_ operation: String) -> CommandInvocation {
        CommandInvocation(executable: sshExecutable, arguments: options + ["-O", operation, "--", environment.host])
    }

    /// BatchMode alone is insufficient: ssh otherwise falls back to a new
    /// connection if the master disappears. The failing proxy closes that race.
    func command(_ args: [String]) -> CommandInvocation {
        var checks = ""
        // Native Panes' control client attaches before it can write the marker that it names itself in.
        let namesItself = args.contains("-N") && args.contains("attach-session")
        if args != ["show-option", "-sqv", markerOption], !namesItself {
            // A server restart must not turn queued IDs into commands against
            // a new server. This nonce belongs only to our attachment/server.
            checks = """
            marker=$(tmux -u show-option -sqv \(Tmux.shellQuote(markerOption))) || exit $?
            if [ -z "$marker" ]; then echo 'Muxify: remote tmux attachment is no longer available.' >&2; exit 75; fi
            """
            if ["switch-client", "display-message"].contains(args.first ?? ""),
               let index = args.firstIndex(of: "-c"), args.indices.contains(index + 1) {
                checks += """

                expected=${marker%%\(Tmux.separator)*}
                actual=$(tmux -u list-clients -F '#{client_name} #{client_pid}' | while IFS= read -r line; do
                    tty=${line% *}
                    pid=${line##* }
                    if [ "$tty" = \(Tmux.shellQuote(args[index + 1])) ]; then printf '%s' "$pid"; break; fi
                done)
                if [ "$actual" != "$expected" ]; then echo 'Muxify: remote tmux client changed.' >&2; exit 75; fi
                """
            }
        }
        if namesItself { checks = "export MUXIFY_TERMINAL=1" }
        let tmux = "tmux -u " + args.map(Tmux.shellQuote).joined(separator: " ")
        let script: String
        if args.first == "-C" {
            // The Listener attaches with no target and `TmuxEvents` moves it to the Session that the marked Client,
            // the Terminal's, shows; it makes no Session. The SSH master, and so the Terminal, waits for every channel
            // over it. It ends itself once the attachment's marker is gone, which goes when the App Window's
            // Client ends. The control client reads the channel's input, saved before `&` replaces it.
            script = Self.remotePath + "\n" + checks + """

            exec 3<&0
            \(tmux) <&3 &
            listener=$!
            exec 3<&-
            while kill -0 "$listener" 2>/dev/null; do
                sleep 1
                if [ -z "$(tmux -u show-option -sqv \(Tmux.shellQuote(markerOption)) 2>/dev/null)" ]; then
                    kill -HUP "$listener" 2>/dev/null
                    break
                fi
            done
            wait "$listener"
            """
        } else if namesItself {
            // Nothing on the Host clears the marker when the Mac cannot. A later client can have written itself there,
            // so only the name of this one goes. `-N`: a server that is gone stays gone.
            let names = "#{m:'\"$client\"'\(Tmux.separator)*,#{\(markerOption)}}"
            script = Self.remotePath + "\n" + checks + """

            exec 3<&0
            \(tmux) <&3 &
            client=$!
            exec 3<&-
            wait "$client"
            status=$?
            tmux -u -N if-shell -F '\(names)' 'set-option -su \(markerOption)' >/dev/null 2>&1
            exit "$status"
            """
        } else {
            script = Self.remotePath + "\n" + checks + "\nexec " + tmux
        }
        return CommandInvocation(executable: sshExecutable, arguments: options + [
            "-T", "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false",
            "--", environment.host, "exec /bin/sh -c " + Tmux.shellQuote(script),
        ])
    }

    /// A tmux Client with a terminal over the master, for the temporary Client of native Panes.
    func terminalChannel(_ args: [String]) -> CommandInvocation {
        let script = Self.remotePath + """

        if ! command -v infocmp >/dev/null 2>&1 || ! infocmp "$TERM" >/dev/null 2>&1; then TERM=xterm-256color; fi
        export TERM COLORTERM=truecolor
        exec tmux -u -T RGB \(args.map(Tmux.shellQuote).joined(separator: " "))
        """
        return CommandInvocation(executable: sshExecutable, arguments: options + [
            "-tt", "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false",
            "--", environment.host, "exec /bin/sh -c " + Tmux.shellQuote(script),
        ])
    }

    /// Runs `script` with /bin/sh on the remote machine, over the master like
    /// tmux commands, with `arguments` as its positional parameters.
    func script(_ script: String, arguments: [String] = []) -> CommandInvocation {
        let words = [Self.remotePath + "\n" + script, "muxify"] + arguments
        return CommandInvocation(executable: sshExecutable, arguments: options + [
            "-T", "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "ProxyCommand=/usr/bin/false",
            "--", environment.host, "exec /bin/sh -c " + words.map(Tmux.shellQuote).joined(separator: " "),
        ])
    }

    /// The Host Server, `muxify server`, as a channel of the master like the execs (ADR 0088):
    /// it never signs in on its own and never outlives the master. Its stdin and stdout are the protocol's.
    /// `executable` is the Debug app's own upload; nil finds the Host CLI.
    func serverInvocation(executable: String? = nil) -> CommandInvocation {
        script(Self.findHostCLI(at: executable) + "\nexec \"$muxify\" server")
    }

    /// `findHostCLI`, or `executable` when there is one: the Debug app's own upload, which exits 127 too when it is
    /// gone.
    static func findHostCLI(at executable: String?) -> String {
        guard let executable else { return findHostCLI }
        return """
        muxify=\(Tmux.shellQuote(executable))
        [ -x "$muxify" ] || { echo "muxify: $muxify is not there" >&2; exit 127; }
        """
    }

    /// Finds the Host CLI as the install and the phone do: on the PATH, in `~/.local/bin`, then, on a Mac only,
    /// Muxify.app's own. Exits 127 with no line on stdout when there is none.
    static let findHostCLI = """
    bundle=\(Tmux.shellQuote(HostCLI.appBundleCLI))
    if muxify=$(command -v muxify 2>/dev/null) && [ -x "$muxify" ]; then :
    elif [ -x "$HOME/.local/bin/muxify" ]; then muxify=$HOME/.local/bin/muxify
    elif [ "$(uname -s)" = Darwin ] && [ -x "$bundle" ]; then muxify=$bundle
    else echo 'muxify: the Host CLI is not installed' >&2; exit 127
    fi
    """

    /// Prints the first line of the Host CLI's `--version`, for the reason a window gives when that CLI has no
    /// server mode. An old CLI prints nothing.
    static func hostCLIVersionScript(at executable: String? = nil) -> String {
        findHostCLI(at: executable) + "\n\"$muxify\" --version 2>/dev/null | head -n 1"
    }

    /// The Session that Start a Session… starts on the remote machine: its name, and its folder there.
    struct NewSession: Equatable {
        let name: String
        let folder: String
    }

    /// The `ssh` that a Surface runs when the sign-in needs the user: a key's passphrase or a new host key (ADR 0006).
    /// It asks there, then holds the master for as long as it runs. With a master already there, it only rides on it.
    func signInInvocation() -> CommandInvocation {
        let ssh = CommandInvocation(executable: sshExecutable, arguments: options + [
            "-T", "-o", "ControlMaster=auto", "-o", "ControlPersist=no",
            "--", environment.host, "exec /bin/sh -c " + Tmux.shellQuote("exec cat >/dev/null"),
        ])
        return CommandInvocation(executable: "/bin/sh", arguments: ["-c", "export SSH_ASKPASS_REQUIRE=never; exec " + ssh.commandLine])
    }

    /// Whether `message`, what a BatchMode `ssh` said, is of a sign-in that needs the user.
    static func needsSignIn(_ message: String) -> Bool {
        let error = message.lowercased()
        return error.contains("permission denied") || error.contains("host key verification failed")
    }

    /// The master that the app owns (ADR 0006, ADR 0142). It asks nothing: a sign-in that needs a passphrase or a new
    /// host key fails, and `signInInvocation` asks for it. Its own session reads the app's input, so the master ends
    /// when the app ends, also after a crash.
    func masterInvocation() -> CommandInvocation {
        CommandInvocation(executable: sshExecutable, arguments: options + [
            "-T", "-M", "-o", "ControlPersist=no", "-o", "BatchMode=yes",
            "--", environment.host, "exec /bin/sh -c " + Tmux.shellQuote("exec cat >/dev/null"),
        ])
    }

    private var snapshotStart: String { "Muxify snapshot \(nonce)" }
    private var snapshotEnd: String { "Muxify snapshot end \(nonce)" }

    /// Two parts of a script: `report()`, and then what reads the server's inventory and writes it in the form that
    /// `snapshot(reported:)` reads.
    private var snapshotReport: (report: String, reportSnapshot: String) {
        let snapshotCommand = "tmux -u " + Tmux.snapshotArguments.map(Tmux.shellQuote).joined(separator: " ")
        let report = """
        report() {
            printf '%s\\n' \(Tmux.shellQuote(snapshotStart))
            cat
            printf '%s\\n' \(Tmux.shellQuote(snapshotEnd))
        }
        """
        let reportSnapshot = """
        if snapshot=$(\(snapshotCommand) 2>/dev/null); then
            reports=$(printf '%s\\n' "$snapshot" | /bin/sh -c \(Tmux.shellQuote(Tmux.codexReportsForInventoryScript)))
            printf '%s\\n%s\\n%s\\n' "${HOME}\(Tmux.separator)$(uname -n)" "$snapshot" "$reports" | report
        elif absence=$(tmux -u has-session 2>&1); then
            :
        else
            case "$absence" in
                *"no server running"*|*"no sessions"*|*"error connecting"*"No such file or directory"*)
                    printf '%s\\nempty\\n' "${HOME}\(Tmux.separator)$(uname -n)" | report ;;
            esac
        fi
        """
        return (report, reportSnapshot)
    }

    /// Runs once the App Window's Client ended: it clears the marker, which ends the channels that wait for it, and
    /// reports the inventory that is left.
    func closingInvocation() -> CommandInvocation {
        let (report, reportSnapshot) = snapshotReport
        return script("tmux -u set-option -su \(Tmux.shellQuote(markerOption)) 2>/dev/null\n\(report)\n\(reportSnapshot)")
    }

    /// Runs over the master once, before the App Window's Client attaches, and prints the Window it attaches to. With no
    /// Session of the user's there, it prints nothing and starts none by itself (Start a Session… chooses the folder),
    /// unless `newSession` names the Session to go to, or to start in its folder. It takes `window` while that is there,
    /// else the Window of `@muxify_last_window`. Without either, `picksLatestSession` takes the Session with the latest
    /// activity, else the first Window. It also gives back a status line that an older Muxify hid.
    func preparation(window: WindowID?, picksLatestSession: Bool, newSession: NewSession?) -> CommandInvocation {
        let windowShape = Tmux.shellQuote("#{window_id}")
        let chosen = newSession.map { session in
            """
            target=$(tmux -u list-windows -t \(Tmux.shellQuote("=" + session.name)) -F \(windowShape) 2>/dev/null | head -n 1)
            if [ -z "$target" ]; then
                target=$(tmux -u new-session -d -s \(Tmux.shellQuote(session.name)) -c \(Tmux.shellQuote(session.folder)) -P -F \(windowShape)) || exit $?
            fi
            """
        } ?? """
        tmux -u list-sessions -F . 2>/dev/null | grep -q . || exit 0
        target=\(window.map { Tmux.shellQuote($0.rawValue) }
                    ?? "$(tmux -u show-options -gqv \(Tmux.shellQuote(Tmux.lastWindowOption)) 2>/dev/null)")
        """
        return script("""
        if ! command -v tmux >/dev/null 2>&1; then
            echo 'Muxify: tmux was not found on the remote machine.' >&2
            exit 127
        fi
        version=$(tmux -u -V)
        version=${version#tmux }
        major=${version%%.*}
        minor=${version#*.}
        minor=${minor%%[!0-9]*}
        case "$major:$minor" in *[!0-9:]*|:*) echo 'Muxify: could not determine the remote tmux version.' >&2; exit 2;; esac
        if [ "$major" -lt 3 ] || { [ "$major" -eq 3 ] && [ "${minor:-0}" -lt 2 ]; }; then
            echo 'Muxify: remote tmux 3.2 or newer is required.' >&2
            exit 2
        fi
        # A server that this script starts gives its Panes this environment.
        TERM=xterm-256color
        export TERM COLORTERM=truecolor MUXIFY_TERMINAL=1
        # An earlier Muxify's Listener sat in a Session of its own; it goes, so it neither counts nor gets the Terminal.
        tmux -u kill-session -t \(Tmux.shellQuote("=" + EnvironmentPublisher.leftoverWatchSession)) 2>/dev/null
        (
        \(TmuxStatusLine.givingBack(tmux: "tmux -u", unlessATerminalIsAttached: true))
        )
        \(chosen)
        if [ -n "$target" ] && ! tmux -u list-panes -t "$target" >/dev/null 2>&1; then target=; fi
        \(picksLatestSession
            ? "if [ -z \"$target\" ]; then target=$(tmux -u list-sessions -F '#{session_activity} #{session_id}' | sort -rn | head -n 1 | cut -d ' ' -f 2); fi"
            : "if [ -z \"$target\" ]; then target=$(tmux -u list-windows -a -F '#{window_id}' | head -n 1); fi")
        tmux -u display-message -p -t "$target" \(windowShape)
        """)
    }

    private static let remotePath = "unset TMUX TMUX_PANE\nPATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin\"; export PATH"

    func snapshot(reported text: String) -> TmuxSnapshot? {
        let lines = text.components(separatedBy: .newlines)
        guard let start = lines.lastIndex(of: snapshotStart),
              let end = lines[(start + 1)...].firstIndex(of: snapshotEnd) else { return nil }
        var records = Array(lines[(start + 1)..<end])
        if records.last == "" { records.removeLast() }
        guard records.count >= 2 else { return nil }
        let metadata = records[0].components(separatedBy: Tmux.separator)
        guard metadata.count == 2 else { return nil }
        let payload = records[1...].joined(separator: "\n")
        var snapshot = payload == "empty"
            ? TmuxSnapshot(windows: [], clients: [], panes: [], lastWindowID: nil, serverRunning: false)
            : Tmux.parseSnapshot(payload)
        guard payload == "empty" || snapshot.serverID != nil else { return nil }
        snapshot.stampHost(home: metadata[0], hostName: metadata[1])
        return snapshot
    }

    /// Whether what SSH said is a failure of the way to the host, which another try can get past.
    static func isTransportFailure(_ message: String) -> Bool {
        let error = message.lowercased()
        // Authentication/setup failures require user action; reconnecting may
        // otherwise repeatedly ask for a passphrase or host-key approval.
        if ["permission denied", "host key verification failed", "host identification has changed",
                 "no such identity", "unprotected private key", "too many authentication failures",
                 "muxify: tmux", "muxify: remote tmux", "muxify: could not determine"].contains(where: error.contains) { return false }
        // A cancelled verification/passphrase prompt can also exit 255.
        // Only transport failures should automatically acquire another master.
        return ["connection reset", "connection refused", "timed out", "broken pipe", "no route to host",
                "network is unreachable", "network is down", "not responding", "could not resolve hostname"]
            .contains(where: error.contains) || (error.contains("connection") && error.contains("closed"))
    }

    func cleanup() {
        guard ownsDirectory else { return }
        ownsDirectory = false
        try? FileManager.default.removeItem(at: directory)
    }
    deinit { cleanup() }
}
