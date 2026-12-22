// A process that the studio started and has to find again later, by a record it stored: the remote server, the app an agent tests.
// The pid alone is not enough. Once that process has ended, or the Mac was restarted, macOS gives the same number to any other
// program, and the studio would quit or tap in something of the owner's.
@_spi(Internal) import SwilChainCore
import Foundation

enum StoredProcess {
    /// When a process started, in microseconds since 1970. Nil when there is none with this pid.
    private static func started(_ pid: pid_t) -> Int? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_starttime
        return Int(t.tv_sec) * 1_000_000 + Int(t.tv_usec)
    }

    /// Put a process into the record that is about to be stored.
    static func remember(_ pid: pid_t, in record: inout JSON) {
        record["pid"] = .int(Int(pid))
        record["pid_started"] = J(started(pid))
    }

    /// The recorded process, if it still runs. A record without a start time comes from an older version: there the pid has to do.
    static func running(_ record: JSON) -> pid_t? {
        guard let pid = pid_t(exactly: record["pid"].int), pid > 0, kill(pid, 0) == 0 else { return nil }
        return record["pid_started"].isNull || record["pid_started"].int == started(pid) ? pid : nil
    }
}
