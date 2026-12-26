import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The processes on the terminals of Panes, for `PaneCommandLines`: one row for each, in the form of
/// `PaneCommandLines.script`.
public enum PaneProcesses {
    /// `terminals` are paths such as `/dev/ttys004`. Nil when nothing could be read.
    ///
    /// On macOS this asks the kernel about these terminals only. `ps` lists every process of the Mac and then picks its
    /// rows, and the kernel's list waits while any program is between its launch and its first instruction. When macOS
    /// checks that program first, this can take longer than a command may run.
    public static func rows(on terminals: [String], runner: CommandRunner = CommandRunner()) -> String? {
        #if canImport(Darwin)
        return Set(terminals).sorted().flatMap { processes(on: $0).compactMap { row($0, runner: runner) } }.joined(separator: "\n")
        #else
        return try? runner.run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", PaneCommandLines.script]))
        #endif
    }

    #if canImport(Darwin)
    private static func processes(on terminal: String) -> [pid_t] {
        var device = stat()
        guard stat(terminal, &device) == 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: 256)
        while true {
            let size = Int32(pids.count * MemoryLayout<pid_t>.stride)
            let read = Int(proc_listpids(UInt32(PROC_TTY_ONLY), UInt32(bitPattern: device.st_rdev), &pids, size))
            guard read >= Int(size) else { return pids.prefix(max(0, read) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }.sorted() }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
    }

    /// The kernel tells a user nothing of another user's program, nor of one that runs as another user, such as `sudo`
    /// or `top`. `ps` may read those, and for one pid it lists no other process.
    private static func row(_ pid: pid_t, runner: CommandRunner) -> String? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            guard errno == EPERM else { return nil }
            return try? runner.run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", PaneCommandLines.script(of: pid)]))
                .trimmingCharacters(in: .newlines)
        }
        let device = dev_t(bitPattern: info.e_tdev)
        guard let terminal = devname(device, S_IFCHR).map({ String(cString: $0) }) else { return nil }
        let name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let line: String = arguments(of: pid) ?? "(\(name))"
        return "\(pid) \(info.pbi_pgid) \(info.e_tpgid) \(terminal) \(line)"
    }

    /// The program's arguments on one line, with control characters escaped as `ps` does. Nil for a process that ends.
    /// The kernel gives the argument count, the executable's path, zero bytes, and then each argument with a zero byte.
    private static func arguments(of pid: pid_t) -> String? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let countSize = MemoryLayout<Int32>.size
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > countSize else { return nil }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        let words = bytes[countSize..<size].drop { $0 != 0 }.drop { $0 == 0 }
            .split(separator: 0, maxSplits: count, omittingEmptySubsequences: false).prefix(count)
        guard !words.isEmpty else { return nil }
        return words.map { word in
            String(decoding: word, as: UTF8.self).unicodeScalars.map { scalar in
                scalar.value < 0x20 || scalar.value == 0x7f ? String(format: "\\%03o", scalar.value) : String(scalar)
            }.joined()
        }.joined(separator: " ")
    }
    #endif
}
