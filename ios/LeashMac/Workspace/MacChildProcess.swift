import Darwin
import Foundation

/// A child process and this side of its pipes. Belongs to the one thread that runs it (see `MacProcessRunner`).
///
/// Not Foundation's `Process`: that one has no process group to signal, and gives no say over what the child inherits.
final class MacChildProcess {
    let pid: pid_t
    private(set) var input: Int32?
    private(set) var out: Int32?
    private(set) var err: Int32?
    private var reaped = false { didSet { tree.rootIsWaitedFor = reaped } }
    /// Pipes that were still open when they were given up.
    private var leftOpen: [any DispatchSourceRead] = []
    private var tree: MacProcessTree

    enum Source { case out, err }

    var outputsClosed: Bool { out == nil && err == nil }

    init(_ command: MacProcessRunner.Command, keepsInput: Bool) throws {
        var mine: [Int32] = []
        var theirs: [Int32] = []
        defer { for fd in theirs { close(fd) } }
        func fail(_ what: String, _ code: Int32) -> MacWorkspaceError {
            for fd in mine { close(fd) }
            return MacWorkspaceError("cannot start \(command.executable): \(what)\(String(cString: strerror(code)))")
        }
        func pipe(childReads: Bool) throws {
            guard let ends = Self.makePipe() else { throw fail("", errno) }
            mine.append(childReads ? ends.write : ends.read)
            theirs.append(childReads ? ends.read : ends.write)
        }
        if keepsInput {
            try pipe(childReads: true)
        } else {
            let null = open("/dev/null", O_RDONLY | O_CLOEXEC)
            guard null >= 0 else { throw fail("", errno) }
            theirs.append(null)
        }
        try pipe(childReads: false)
        if !command.mergesErrors { try pipe(childReads: false) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for (target, fd) in theirs.enumerated() { posix_spawn_file_actions_adddup2(&actions, fd, Int32(target)) }
        if command.mergesErrors { posix_spawn_file_actions_adddup2(&actions, 1, 2) }
        if let directory = command.directory { posix_spawn_file_actions_addchdir(&actions, directory) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // a group of its own, default signal handling, and nothing of this app's open files
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)

        var arguments: [UnsafeMutablePointer<CChar>?] = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        var environment: [UnsafeMutablePointer<CChar>?] = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in arguments + environment { free(pointer) } }
        var child: pid_t = 0
        let code = posix_spawn(&child, command.executable, &actions, &attributes, &arguments, &environment)
        guard code == 0 else { throw fail("", code) }
        pid = child
        tree = MacProcessTree(root: child)
        for fd in mine { _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) }
        if keepsInput {
            // a child that has quit must not take the app with it
            _ = fcntl(mine[0], F_SETNOSIGPIPE, 1)
            input = mine.removeFirst()
        }
        out = mine[0]
        err = command.mergesErrors ? nil : mine[1]
    }

    deinit { letGo() }

    /// Both ends closed on exec, and never one of the three standard files.
    private static func makePipe() -> (read: Int32, write: Int32)? {
        var raw: [Int32] = [-1, -1]
        guard Darwin.pipe(&raw) == 0 else { return nil }
        let ends = raw.map { fcntl($0, F_DUPFD_CLOEXEC, 3) }
        for fd in raw { close(fd) }
        guard ends[0] >= 0, ends[1] >= 0 else {
            for fd in ends where fd >= 0 { close(fd) }
            return nil
        }
        return (ends[0], ends[1])
    }

    // MARK: pipes

    /// Waits until there is something to do, at most `milliseconds`.
    func wait(milliseconds: Int32, wantsToWrite: Bool) -> (out: Bool, err: Bool, input: Bool) {
        // a file of -1 is skipped by poll
        var files = [pollfd(fd: out ?? -1, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: err ?? -1, events: Int16(POLLIN), revents: 0),
                     pollfd(fd: wantsToWrite ? input ?? -1 : -1, events: Int16(POLLOUT), revents: 0)]
        guard poll(&files, nfds_t(files.count), milliseconds) > 0 else { return (false, false, false) }
        return (files[0].revents != 0, files[1].revents != 0, files[2].revents != 0)
    }

    /// What there is to read now; nil at the end (the file is closed then) or when nothing is there.
    func read(_ which: Source) -> Data? {
        guard let fd = which == .out ? out : err else { return nil }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count > 0 { return Data(buffer[..<count]) }
        if count < 0, errno == EAGAIN || errno == EINTR { return nil }
        close(fd)
        if which == .out { out = nil } else { err = nil }
        return nil
    }

    /// Writes what fits and takes it off `data`. A child that does not listen any more is not an error here: it shows in
    /// its output and exit.
    func write(_ data: inout Data) {
        guard let input else { data = Data(); return }
        let count = data.withUnsafeBytes { Darwin.write(input, $0.baseAddress, $0.count) }
        if count > 0 {
            data = Data(data.dropFirst(count))
        } else if count < 0, errno != EAGAIN, errno != EINTR {
            closeInput()
            data = Data()
        }
    }

    /// The child reads to the end of what it was sent.
    func closeInput() {
        if let input { close(input) }
        input = nil
    }

    /// Gives up the pipes. One that is still open belongs to something the child left running: its output is read on, so
    /// that it does not block or die of it.
    func letGo() {
        closeInput()
        for fd in [out, err] {
            guard let fd else { continue }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
            source.setEventHandler {
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) { source.cancel() }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            leftOpen.append(source)
        }
        out = nil
        err = nil
    }

    // MARK: its end

    /// What runs on after it. Only once it is waited for and its pipes are given up.
    var left: MacLeftProcesses { MacLeftProcesses(tree, outputs: leftOpen) }

    /// Whether it has exited. Leaves it to be waited for, so its id (the group's too) is not given to another process.
    func hasExited() -> Bool {
        guard !reaped else { return true }
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_signo == SIGCHLD
    }

    /// Notes what it has started by now: that is found again when its parent is gone.
    func look() { tree.look() }

    /// Signals its group, and what it started that is in another one.
    func signalAll(_ signal: Int32) {
        guard !reaped else { return }
        // the second time for what was started during the first
        for _ in 0..<(signal == SIGKILL ? 2 : 1) {
            tree.look()
            kill(-pid, signal)
            tree.signalThoseOutsideTheGroup(signal)
        }
    }

    /// Its wait status; nil when it is still there after `seconds` (then it is waited for in the background).
    func reap(within seconds: TimeInterval) -> Int32? {
        let deadline = MacProcessRunner.now() + seconds
        var status: Int32 = 0
        while true {
            let got = waitpid(pid, &status, WNOHANG)
            if got == pid { reaped = true; return status }
            if got < 0, errno != EINTR { reaped = true; return nil }
            if MacProcessRunner.now() >= deadline { break }
            usleep(5_000)
        }
        let pid = pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
        reaped = true
        return nil
    }

    /// For a child that has said all that was wanted: closes its stdin, and ends what does not leave by itself.
    func endInBackground() {
        // while what it started can still be told by its parent
        tree.look()
        letGo()
        Thread.detachNewThread { [self] in
            waitForExit(1)
            signalAll(SIGTERM)
            waitForExit(MacProcessRunner.termGrace)
            signalAll(SIGKILL)
            _ = reap(within: MacProcessRunner.killGrace)
        }
    }

    private func waitForExit(_ seconds: TimeInterval) {
        let deadline = MacProcessRunner.now() + seconds
        while !hasExited(), MacProcessRunner.now() < deadline { usleep(20_000) }
    }
}
