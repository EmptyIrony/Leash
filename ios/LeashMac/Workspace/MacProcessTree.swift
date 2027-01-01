import Darwin

/// What a child has started, and what that has started. The members of its group are found by the group. Those that left it,
/// as `setsid` does, are found by who started them: one whose parent had quit before the first look, as a daemon arranges
/// it, is not found.
struct MacProcessTree {
    /// Leads its group.
    let root: pid_t
    /// Its id is its own until then, and later only for as long as somebody is in its group.
    var rootIsWaitedFor = false
    private var known: [MacProcessTable.Entry] = []

    init(root: pid_t) { self.root = root }

    /// Whether none of them ran at the last look.
    var isEmpty: Bool { known.isEmpty }

    /// Looks again. One seen before stays known when what started it is gone.
    mutating func look() {
        let table = MacProcessTable.all()
        guard !table.isEmpty else { return }
        let children = Dictionary(grouping: table, by: \.parent)
        var found = table.filter { now in known.contains { $0.pid == now.pid && $0.start == now.start } }
        var seen = Set(found.map(\.pid) + [root])
        if !rootIsWaitedFor || found.contains(where: { $0.group == root }) {
            for member in table where member.group == root && seen.insert(member.pid).inserted { found.append(member) }
        }
        var open = found.map(\.pid) + (rootIsWaitedFor ? [] : [root])
        while let next = open.popLast() {
            for child in children[next] ?? [] where seen.insert(child.pid).inserted {
                found.append(child)
                open.append(child.pid)
            }
        }
        known = found
    }

    func signalThoseOutsideTheGroup(_ signal: Int32) {
        for process in known where process.group != root { kill(process.pid, signal) }
    }

    func signalEach(_ signal: Int32) {
        for process in known { kill(process.pid, signal) }
    }
}
