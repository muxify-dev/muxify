import Foundation

/// The Session Helper: the small app in Muxify.app that each local tmux command runs through, and that owns each
/// server such a command starts (ADR 0108).
public enum SessionHelper {
    /// The helper of the running program, nil outside an app bundle, as in a test, a `swift build` or on Linux.
    public static let current: String? = Bundle.main.executablePath.flatMap(executable(forProgramAt:))

    /// The helper in the app bundle that holds `program`: the app's own executable in Contents/MacOS, or the bundled
    /// `muxify` in Contents/Resources/bin, also through a link to it such as ~/.local/bin/muxify.
    public static func executable(forProgramAt program: String) -> String? {
        var folder = (Folder.local(program).real as NSString).deletingLastPathComponent
        while folder != "/" && !folder.isEmpty {
            if (folder as NSString).lastPathComponent == "Contents",
               ((folder as NSString).deletingLastPathComponent as NSString).pathExtension == "app" {
                let helper = folder + "/Helpers/Muxify Session Helper.app/Contents/MacOS/Muxify Session"
                return FileManager.default.isExecutableFile(atPath: helper) ? helper : nil
            }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The grants of the helper, which is what a program in a Pane gets. Nil outside an app bundle, and when the
    /// helper does not answer. It takes about two seconds: call it off the main thread.
    public static func check() -> GrantReport? {
        guard let helper = current,
              let output = try? CommandRunner().run(CommandInvocation(executable: helper, arguments: ["--check"]), timeout: 10)
        else { return nil }
        return GrantReport.parse(output)
    }

    /// Makes the helper show macOS's own prompt for Accessibility. Other grants have none that an app can ask for.
    public static func requestAccessibility() {
        guard let helper = current else { return }
        _ = try? CommandRunner().run(CommandInvocation(executable: helper, arguments: ["--request", "accessibility"]), timeout: 10)
    }
}
