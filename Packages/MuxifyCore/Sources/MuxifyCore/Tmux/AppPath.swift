import Foundation

/// The PATH the app gives its child processes, such as git, tmux and ssh, before it puts its own `bin` folder first.
/// `make bench-git` runs the Git View's reads with it too.
public enum AppPath {
    /// The PATH launchd gives an app started from the Finder or the Dock.
    public static let launchd = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// `inherited`, or launchd's PATH, with Homebrew's and /usr/local's bin folders first when it lacks them: an app
    /// started from the Finder gets a short PATH.
    public static func folders(inherited: String?) -> [String] {
        var path = (inherited ?? launchd).split(separator: ":").map(String.init)
        for folder in ["/usr/local/bin", "/opt/homebrew/sbin", "/opt/homebrew/bin"] where !path.contains(folder) {
            path.insert(folder, at: 0)
        }
        return path
    }
}
