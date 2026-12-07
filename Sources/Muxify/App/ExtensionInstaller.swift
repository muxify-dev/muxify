import AppKit
import MuxifyCore

/// Muxify ▸ Install Extensions: runs the installer bundled at
/// `Contents/Resources/extensions/install.sh`, which installs or updates the
/// bundled Extension of every Agent whose config directory exists, then shows
/// what it printed.
enum ExtensionInstaller {
    private static var script: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("extensions/install.sh"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Runs the installer and shows its result. `completion` runs after the alert is closed, so the caller can look
    /// again at what the install changed.
    @MainActor static func run(completion: @escaping @MainActor () -> Void = {}) {
        guard let script else {
            showAlert(failed: true, text: "The installer is missing from the app bundle (Contents/Resources/extensions/install.sh).")
            completion()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let (failed, text) = execute(script)
            Task { @MainActor in
                showAlert(failed: failed, text: text)
                completion()
            }
        }
    }

    /// The dry run `install.sh --check`: what each Agent's installed Extension lacks. Nil when the installer is
    /// missing or printed no line of a report. Call it off the main thread.
    static func check() -> ExtensionCheckReport? {
        guard let script, let result = try? launch(script, arguments: ["--check"]) else { return nil }
        let report = ExtensionCheckReport(output: result.out)
        return report.agents.isEmpty ? nil : report
    }

    /// Runs the installer with the app's own environment: `HOME`, and the
    /// `PATH` that `AppEnvironment.prepare()` extended with Homebrew so the
    /// installer finds `jq`. Returns whether it failed and the text to show.
    private static func execute(_ script: URL) -> (failed: Bool, text: String) {
        let result: (status: Int32, out: String, err: String)
        do {
            result = try launch(script, arguments: [])
        } catch {
            return (true, "Couldn't run the installer: \(error.localizedDescription)")
        }
        guard result.status == 0 else {
            // The per-Agent lines say which Agent failed and why; stderr has
            // anything the installer's tools complained about.
            let parts = [result.out, result.err].filter { !$0.isEmpty }
            let detail = parts.isEmpty ? "The installer exited with status \(result.status)." : parts.joined(separator: "\n\n")
            return (true, detail)
        }
        return (false, result.out.isEmpty ? "The installer printed nothing." : result.out)
    }

    /// Runs the installer with `arguments` and waits. Throws when it could not start.
    private static func launch(_ script: URL, arguments: [String]) throws -> (status: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path] + arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        let exit = try process.start()
        let out = trimmed(stdout.fileHandleForReading.readDataToEndOfFile())
        let err = trimmed(stderr.fileHandleForReading.readDataToEndOfFile())
        exit.wait()
        return (process.terminationStatus, out, err)
    }

    private static func trimmed(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor private static func showAlert(failed: Bool, text: String) {
        ModalAlert.show(ModalAlert.Request(title: failed ? "Couldn't install Extensions" : "Extensions installed",
                                              text: text, style: failed ? .warning : .informational))
    }
}
