#if os(macOS)
import Darwin
import Foundation

/// Finds the process of a command-line agent session, which has no link to open, so the app it
/// runs in can be brought forward instead.
public enum SessionProcess {
    /// The command each tool runs as.
    static let commands = ["claude-code": "claude", "codex": "codex", "gemini-cli": "gemini"]

    /// For each of this user's processes running `tool` in `cwd`, newest first, the process and
    /// its ancestors, nearest first. Empty for a tool with no known command.
    public static func lineages(tool: String?, cwd: String?) -> [[pid_t]] {
        guard let command = tool.flatMap({ commands[$0] }), let cwd, !cwd.isEmpty else { return [] }
        let want = resolved(cwd)
        return pids().filter { runs(command, arguments: arguments(of: $0)) && directory(of: $0).map(resolved) == want }
            .compactMap { pid in info(pid).map { (pid, $0.kp_proc.p_un.__p_starttime.tv_sec) } }
            .sorted { $0.1 > $1.1 }
            .map { lineage(of: $0.0) }
    }

    /// Whether `arguments` start `command`: directly, or as a script its interpreter runs.
    static func runs(_ command: String, arguments: [String]) -> Bool {
        arguments.prefix(2).contains { ($0 as NSString).lastPathComponent == command }
    }

    private static func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    private static func pids() -> [pid_t] {
        // Room for processes that start between the two calls.
        var out = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&out, Int32(out.count * MemoryLayout<pid_t>.stride))
        return out.prefix(Int(max(0, n))).filter { $0 > 1 }
    }

    /// By `sysctl`, because `proc_pidinfo` refuses other users' processes, and Terminal starts
    /// each shell through `login`, which runs as root.
    static func info(_ pid: pid_t) -> kinfo_proc? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var i = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        return sysctl(&mib, 4, &i, &size, nil, 0) == 0 && size > 0 ? i : nil
    }

    private static func lineage(of pid: pid_t) -> [pid_t] {
        var out = [pid]
        while out.count < 32, let parent = info(out[out.count - 1]).map({ $0.kp_eproc.e_ppid }), parent > 1, !out.contains(parent) {
            out.append(parent)
        }
        return out
    }

    private static func directory(of pid: pid_t) -> String? {
        var i = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &i, size) == size else { return nil }
        return withUnsafeBytes(of: &i.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The first two arguments. `KERN_PROCARGS2` is the count, the executable's path, padding
    /// zeros, then the arguments, each ending in a zero.
    private static func arguments(of pid: pid_t) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        let rest = buffer[4..<size].drop { $0 != 0 }.drop { $0 == 0 }
        return rest.split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
            .prefix(min(2, max(0, count))).map { String(decoding: $0, as: UTF8.self) }
    }
}
#endif
