import Darwin

/// The processes of this Mac, as the kernel lists them.
enum MacProcessTable {
    struct Entry {
        var pid: pid_t
        var parent: pid_t
        var group: pid_t
        /// When it began, in microseconds. With the pid it names one process: pids are given again.
        var start: Int64
    }

    /// Without those that have ended and were not waited for yet. Empty when the kernel does not tell.
    static func all() -> [Entry] {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        let stride = MemoryLayout<kinfo_proc>.stride
        // more can start between the two questions
        for _ in 0..<5 {
            var size = 0
            guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
            var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
            size = list.count * stride
            if sysctl(&name, 3, &list, &size, nil, 0) == 0 {
                return list.prefix(size / stride).compactMap { info in
                    guard Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
                    let began = info.kp_proc.p_un.__p_starttime
                    return Entry(pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid,
                                 start: Int64(began.tv_sec) * 1_000_000 + Int64(began.tv_usec))
                }
            }
            guard errno == ENOMEM else { return [] }
        }
        return []
    }
}
