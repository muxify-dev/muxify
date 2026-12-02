import Foundation
import MuxifyCore

// `make bench-git REPOS="<path> <path> …"`: times the reads the Git View sends for each repository, as the app runs
// them on this Mac: through `GitReader` and its `/bin/sh` scripts, with the PATH the app gives its child processes. It
// prints each read's minimum and median over `runs` runs, in milliseconds, and the sum of the reads that the open waits on
// in turn for Changes and its first diff.
// It only reads: the reads write nothing to a repository (`GIT_OPTIONAL_LOCKS=0`), and it starts no tmux.

/// How many times each read runs.
let runs = 5

/// A read the bench times, and when the Git View sends it: `open`, `beside` the open's reads, or the tab that sends it.
struct Timed {
    let read: GitRead
    let when: String
    var times: [TimeInterval] = []
    var failure: String?

    var isOnOpen: Bool { when == "open" }
}

/// The reads the Git View sends for the repository that `snapshot` read: on opening, `changes` and then the first
/// change's diff, with `status` beside them for the other tabs; then the HEAD commit's diff in History, and a branch's log
/// in Branches.
func reads(_ folder: String, _ snapshot: GitSnapshot) -> [Timed] {
    var reads = [Timed(read: .changes(folder: folder), when: "open"), Timed(read: .status(folder: folder), when: "beside")]
    if let change = snapshot.changes.first {
        reads.append(Timed(read: .change(root: snapshot.root, path: change.path, from: change.originalPath, context: 3,
                                         groups: change.groups), when: "open"))
    }
    if let head = snapshot.commits.first {
        reads.append(Timed(read: .commit(root: snapshot.root, sha: head.sha), when: "History"))
    }
    if let branch = snapshot.branches.first(where: { !$0.isHead }) ?? snapshot.branches.first {
        reads.append(Timed(read: .log(root: snapshot.root, branch: branch.name), when: "Branches"))
    }
    return reads
}

func milliseconds(_ seconds: TimeInterval) -> String {
    String(format: "%.0f", seconds * 1000)
}

func median(_ times: [TimeInterval]) -> TimeInterval {
    let sorted = times.sorted()
    return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
}

func row(_ cells: [String]) -> String {
    zip(cells, [12, 10, 8, 10]).enumerated().map { index, cell in
        let (text, width) = cell
        let padding = String(repeating: " ", count: max(0, width - text.count))
        return index < 2 ? text + padding : padding + text
    }.joined(separator: " ")
}

let folders = Array(CommandLine.arguments.dropFirst())
guard !folders.isEmpty else {
    FileHandle.standardError.write(Data("Name the repositories: make bench-git REPOS=\"<path> <path> …\"\n".utf8))
    exit(2)
}
setenv("PATH", AppPath.folders(inherited: AppPath.launchd).joined(separator: ":"), 1)
// The app looks git's real binary up in the background on its first git command; the bench waits for it.
GitBinary.shared.lookUp()
let reader = GitReader()
let git = GitBinary.shared.binary ?? (try? LocalScripts().runScript("command -v git", arguments: [], timeout: 5))?
    .trimmingCharacters(in: .whitespacesAndNewlines)
print("git: \(git ?? "not found"), \(runs) runs, milliseconds")
var failed = false
for folder in folders {
    print("\n\(folder)")
    let snapshot: GitSnapshot
    do {
        guard let read = try reader.run(.status(folder: folder)).snapshot else { throw GitViewError(message: "status answered no snapshot") }
        snapshot = read
    } catch {
        print("  status failed: \(GitReader.message(for: error))")
        failed = true
        continue
    }
    var timed = reads(folder, snapshot)
    for _ in 0..<runs {
        for index in timed.indices where timed[index].failure == nil {
            let start = ProcessInfo.processInfo.systemUptime
            do { _ = try reader.run(timed[index].read) } catch { timed[index].failure = GitReader.message(for: error) }
            timed[index].times.append(ProcessInfo.processInfo.systemUptime - start)
        }
    }
    print(row(["read", "when", "min", "median"]))
    for read in timed {
        if let failure = read.failure {
            print(row([read.read.name, read.when, "-", "-"]) + "  failed: \(failure)")
            failed = true
        } else {
            print(row([read.read.name, read.when, milliseconds(read.times.min() ?? 0), milliseconds(median(read.times))]))
        }
    }
    let open = timed.filter(\.isOnOpen)
    print(row(["open sum", "", milliseconds(open.map { $0.times.min() ?? 0 }.reduce(0, +)),
               milliseconds(open.map { median($0.times) }.reduce(0, +))]))
}
exit(failed ? 1 : 0)
