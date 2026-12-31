import Darwin

/// What a child has started, and what that has started. A signal to the child's group misses those that left it, as
/// `setsid` does; they are found by who started them. One whose parent had quit before the first look, as a daemon
/// arranges it, is not found.
struct MacProcessTree {
    /// Leads its group. Not waited for yet, so that its id is still its own.
    let root: pid_t
    private var known: [MacProcessTable.Entry] = []

    init(root: pid_t) { self.root = root }

    /// Looks again. One seen before stays known when what started it is gone.
    mutating func look() {
        let table = MacProcessTable.all()
        guard !table.isEmpty else { return }
        let children = Dictionary(grouping: table, by: \.parent)
        var found = table.filter { now in known.contains { $0.pid == now.pid && $0.start == now.start } }
        var seen = Set(found.map(\.pid) + [root])
        var open = Array(seen)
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
}
