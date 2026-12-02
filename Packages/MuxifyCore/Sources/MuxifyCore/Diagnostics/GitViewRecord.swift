import Foundation

/// A `git_view` record: how long the Git View took to draw its frame, to get each read's answer and to show a diff,
/// in milliseconds. It holds times, read names and counts only: never a path, a branch or a repository's name.
public enum GitViewRecord: Equatable, Sendable {
    /// What a diff's time counts from: the open, for its first diff, or the selection that asked for it.
    public enum Since: String, Sendable {
        case open, selection
    }

    /// Where a diff that showed came from: a git read, the diffs its Environment's Git Views share, or what the Git View
    /// already held.
    public enum Source: String, Sendable {
        case git, store, held
    }

    /// The frame first showed, `open` seconds after the open.
    case frame(open: TimeInterval)
    /// A read answered, `took` seconds after it started. `open` is the seconds from the open, for a read sent while
    /// the open was timed. `commits` and `files` are the commits and changed files its answer holds, when it holds them:
    /// for `untracked`, the files it counted.
    case read(name: String, took: TimeInterval, failed: Bool, open: TimeInterval?, commits: Int?, files: Int?)
    /// A diff of `rows` rows showed, `after` seconds after what asked for it.
    case diff(since: Since, after: TimeInterval, from: Source, rows: Int)

    /// The `read` record of `read`, with the counts that `answer` holds; a nil answer is a read that failed.
    public static func read(_ read: GitRead, took: TimeInterval, answer: GitAnswer?, open: TimeInterval?) -> GitViewRecord {
        switch answer {
        case .snapshot(let snapshot)?:
            .read(name: read.name, took: took, failed: false, open: open, commits: snapshot.commits.count,
                  files: snapshot.changes.count)
        case .changes(let changes)?:
            .read(name: read.name, took: took, failed: false, open: open, commits: nil, files: changes.changes.count)
        case .log(let log)?:
            .read(name: read.name, took: took, failed: false, open: open, commits: log.commits.count, files: nil)
        case .untracked(let untracked)?:
            .read(name: read.name, took: took, failed: false, open: open, commits: nil, files: untracked.lines.count)
        case .branches?, .stashes?, .divergence?, .text?, .remote?:
            .read(name: read.name, took: took, failed: false, open: open, commits: nil, files: nil)
        case nil:
            .read(name: read.name, took: took, failed: true, open: open, commits: nil, files: nil)
        }
    }

    public var record: DiagnosticsRecord {
        switch self {
        case .frame(let open):
            return DiagnosticsRecord(.gitView, [("event", "frame"), ("open_ms", Self.milliseconds(open))])
        case .read(let name, let took, let failed, let open, let commits, let files):
            var record = DiagnosticsRecord(.gitView, [("event", "read"), ("read", name), ("ms", Self.milliseconds(took))])
            if let open { record.append("open_ms", Self.milliseconds(open)) }
            if failed { record.append("failed", "true") }
            if let commits { record.append("commits", String(commits)) }
            if let files { record.append("files", String(files)) }
            return record
        case .diff(let since, let after, let source, let rows):
            return DiagnosticsRecord(.gitView, [("event", "diff"), ("\(since.rawValue)_ms", Self.milliseconds(after)),
                                                ("from", source.rawValue), ("rows", String(rows))])
        }
    }

    /// Whole milliseconds: `391`.
    static func milliseconds(_ seconds: TimeInterval) -> String {
        String(Int((max(0, seconds) * 1000).rounded()))
    }
}
