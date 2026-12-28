import Foundation
import MuxifyCore

/// One Browser command (ADR 0057, ADR 0058): it finds the app that serves this tmux server's Browsers, sends one request
/// for the caller's Window, and prints the reply.
struct BrowserAgentInvocation: Equatable {
    /// A Window or a Pane id: `--window`, else `$TMUX_PANE`.
    let target: String
    let tab: UUID?
    let command: BrowserAgentCommand
    let json: Bool
    private let paths: MuxifyPaths
    /// Where `screenshot` writes its PNG.
    var screenshotPath: String?

    init(_ command: BrowserAgentCommand, parsed: ParsedArguments, screenshotPath: String? = nil) throws {
        target = try Self.target(parsed)
        tab = try Self.tab(parsed)
        self.command = command
        json = parsed.flag("--json")
        paths = parsed.paths
        self.screenshotPath = screenshotPath
    }

    func run(using runner: any CLICommandRunning) throws {
        switch try Self.send(command, target: target, tab: tab, paths: paths, using: runner) {
        case .tabs(let tabs):
            if json { print(try Self.json(tabs)) }
            else { tabs.forEach { print(Self.line($0)) } }
        case .opened(let tab): print(json ? try Self.json(tab) : tab.id.uuidString)
        case .value(let text), .snapshot(let text): print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
        case .png(let data):
            guard let screenshotPath else { throw CLIError("Muxify sent a picture for a command that takes none") }
            do { try data.write(to: URL(fileURLWithPath: screenshotPath)) }
            catch { throw CLIError("cannot write \(screenshotPath): \(error.localizedDescription)") }
            print(screenshotPath)
        case .done: break
        case .failure(let message, let exitCode): throw CLIError(message, exitCode: exitCode)
        }
    }

    /// A Window or a Pane id: `--window`, else `$TMUX_PANE`.
    static func target(_ parsed: ParsedArguments) throws -> String {
        guard let target = try parsed.value("--window") ?? parsed.environment["TMUX_PANE"].flatMap({ $0.isEmpty ? nil : $0 }) else {
            throw CLIError("not inside tmux; specify the Window with --window <id> (e.g. --window @12)")
        }
        return target
    }

    static func tab(_ parsed: ParsedArguments) throws -> UUID? {
        guard let tab = try parsed.value("--tab") else { return nil }
        guard let id = UUID(uuidString: tab) else {
            throw CLIError("'\(tab)' is not a Tab id; muxify browser tabs lists them", exitCode: 2)
        }
        return id
    }

    /// A Ref names an element of the last `snapshot`.
    static func ref(_ word: String) throws -> String {
        guard word.first == "e", let number = Int(word.dropFirst()), number > 0, word == "e\(number)" else {
            throw CLIError("'\(word)' is not a Ref; muxify browser snapshot gives each element one, such as e3", exitCode: 2)
        }
        return word
    }

    /// The reply for the caller's Window: the app's, or, when no app answers, that of the `StoredBrowserService`.
    static func send(_ command: BrowserAgentCommand, target: String, tab: UUID?, paths: MuxifyPaths? = nil,
                     using runner: any CLICommandRunning) throws -> BrowserAgentReply {
        let panes = try runner.run("tmux", arguments: ["list-panes", "-t", target, "-F", "#{window_id}"], quiet: true)
        guard panes.status == 0, let window = panes.output.split(separator: "\n").first.map(String.init) else {
            throw CLIError(StoredBrowser.noWindow(target))
        }
        let option = try runner.run("tmux", arguments: ["show-options", "-sqv", BrowserAgentChannel.option], quiet: false)
        guard option.status == 0 else {
            throw CLIError("cannot read tmux: tmux show-options exited with status \(option.status)", exitCode: 2)
        }
        let path = option.output.trimmingCharacters(in: .newlines)
        let request = BrowserAgentRequest(window: window, tab: tab, command: command)
        do {
            guard !path.isEmpty else {
                throw BrowserAgentChannel.Failure.unreachable("Muxify does not serve the Browser of this tmux server")
            }
            return try BrowserAgentChannel.send(request, to: path)
        } catch let failure as BrowserAgentChannel.Failure {
            guard case .unreachable = failure,
                  let reply = try StoredBrowserService(paths: paths, run: { try tmux($0, using: runner) }).reply(to: request)
            else { throw failure.cliError }
            return reply
        }
    }

    /// tmux for the `StoredBrowserService`. `-u`, as `TmuxServer` reads: without a UTF-8 locale, tmux prints the separator
    /// as `_`.
    private static func tmux(_ arguments: [String], using runner: any CLICommandRunning) throws -> String {
        let result = try runner.run("tmux", arguments: ["-u"] + arguments, quiet: true)
        guard result.status == 0 else { throw CLIError("tmux \(arguments[0]) exited with status \(result.status)", exitCode: result.status) }
        return result.output
    }

    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func line(_ tab: BrowserAgentTab) -> String {
        ([tab.id.uuidString, tab.url.isEmpty ? "about:blank" : tab.url, tab.title] + (tab.active ? ["active"] : []))
            .joined(separator: "\t")
    }
}

extension BrowserAgentChannel.Failure {
    /// What the CLI prints when it cannot reach the app.
    var cliError: CLIError {
        switch self {
        case .unreachable(let reason):
            CLIError("cannot reach Muxify: \(reason). Run muxify browser available to check that Muxify shows this tmux server.")
        case .broken(let reason): CLIError(reason)
        }
    }
}
