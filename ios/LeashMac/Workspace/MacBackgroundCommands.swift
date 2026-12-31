import Foundation

/// Commands that run in the background. A command belongs to the conversation that started it and outlives the request and
/// the turn. It also outlives a lost connection to the bridge: a long build must not die of a short network fault, and the
/// agent finds it again by its id. It ends at its time limit, when the agent stops it, when the user switches Local
/// Workspace off or takes the folder back, and when the app quits. So does what it left running (`npm run watch &`),
/// but that has no time limit once the command itself is over.
///
/// Its output goes to a file outside the workspace, which `Read` opens for that conversation alone, by exactly the path the
/// agent was told. The Windows app and `leash-bridge workspace` do the same.
final class MacBackgroundCommands: @unchecked Sendable {
    private static let maxRunning = 16
    private static let maxRunningPerConversation = 8
    /// Finished commands that can still be asked about; the oldest goes first, with its file.
    private static let maxFinished = 40

    private let folder: String
    private let lock = NSLock()
    private var all: [Command] = []
    /// Worktrees that are being merged or removed.
    private var closed: [String] = []

    init(folder: String) { self.folder = folder }

    /// `cancel`: of the request that asks for it. A command it comes too late for is stopped again.
    func start(_ args: WorkspaceBashArgs, conversation: String?, in root: String, shell: MacWorkspaceShell, cancel: MacCancelToken) throws -> WorkspaceCommandState {
        guard let conversation, !conversation.isEmpty else {
            throw MacWorkspaceError("a command can only stay in the background of a conversation, and this call names none")
        }
        // before the lock: it may have to ask the user's shell first
        var line = shell.command(args.command, in: root, timeout: args.timeoutMs / 1000)
        line.mergesErrors = true
        line.patience = 0.25
        let command = try add(line, args.command, conversation: conversation, root: root)
        if cancel.isCancelled {
            command.stop()
            throw MacWorkspaceError("cancelled")
        }
        return command.state(0)
    }

    private func add(_ line: MacProcessRunner.Command, _ text: String, conversation: String, root: String) throws -> Command {
        lock.lock()
        defer { lock.unlock() }
        guard !closed.contains(where: { MacPath.isInside(root, $0) }) else { throw MacWorkspaceError("this worktree is being merged or removed") }
        let running = all.filter(\.isRunning)
        let own = running.filter { $0.conversation == conversation }.count
        guard own < Self.maxRunningPerConversation, running.count < Self.maxRunning else {
            throw MacWorkspaceError("Too many commands are running in the background (\(own) of this conversation, \(running.count) on this computer). Wait for one or stop one with KillShell.")
        }
        try prepareFolder()
        while all.count - running.count >= Self.maxFinished, let oldest = all.firstIndex(where: { !$0.isAlive }) ?? all.firstIndex(where: { !$0.isRunning }) {
            unlink(all.remove(at: oldest).file)
        }
        let id = String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(16))
        let file = "\(folder)/\(id).txt"
        let output = try MacOutputFile(file)
        let child: MacChildProcess
        do { child = try MacChildProcess(line, keepsInput: false) } catch {
            unlink(file)
            throw error
        }
        let command = Command(id: id, conversation: conversation, text: text, file: file, root: root, output: output)
        all.append(command)
        command.follow(child, line)
        return command
    }

    /// How a command stands, once it is over or `waitMs` have passed.
    func look(_ args: WorkspaceCommandArgs, conversation: String?, cancel: MacCancelToken) throws -> WorkspaceCommandState {
        let command = try find(args.id, of: conversation)
        try command.wait(args.waitMs / 1000, cancel: cancel)
        return command.state(args.maxBytes)
    }

    func stop(_ args: WorkspaceCommandArgs, conversation: String?, cancel: MacCancelToken) throws -> WorkspaceCommandState {
        let command = try find(args.id, of: conversation)
        command.stop()
        try command.wait(10, forWhatItLeft: true, cancel: cancel)
        return command.state(args.maxBytes)
    }

    /// The output file `path` names, when it is one of this conversation's.
    func file(_ path: String, of conversation: String?) -> String? {
        guard let command = known.first(where: { $0.conversation == conversation && $0.file == path }) else { return nil }
        // only the file itself: a link put in its place would lead anywhere
        return MacWorkspaceFolder.info(command.file, link: true)?.kind == .file ? command.file : nil
    }

    // MARK: their end

    func stopAll() { stop { _ in true } }

    /// Stops those whose folder `fits`, and what they left running.
    func stop(where fits: (String) -> Bool) {
        for command in known where fits(command.root) && command.isAlive { command.stop() }
    }

    /// Runs `body`, which merges or removes the worktree `tree`. Not while a command works in it, or what one left running
    /// (then `busy` gets its text), and none starts there meanwhile: it would lose its folder, or write what the merge does
    /// not take along.
    func whileNothingRuns<T>(in tree: String, _ body: () throws -> T, busy: (String) -> T) rethrows -> T {
        lock.lock()
        let running = all.first { MacPath.isInside($0.root, tree) && $0.isAlive }
        if running == nil { closed.append(tree) }
        lock.unlock()
        if let running { return busy(running.text) }
        defer {
            lock.lock()
            if let at = closed.firstIndex(of: tree) { closed.remove(at: at) }
            lock.unlock()
        }
        return try body()
    }

    var isIdle: Bool { !known.contains(where: \.isAlive) }

    private var known: [Command] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }

    private func find(_ id: String, of conversation: String?) throws -> Command {
        guard let command = known.first(where: { $0.id == id && $0.conversation == conversation }) else {
            throw MacWorkspaceError("No command \(id) in the background of this conversation. Commands end when Leash quits on this computer, and old ones are forgotten.")
        }
        return command
    }

    /// Private to this user. The first time, files an earlier run of the app left go, when they are more than a day old.
    private func prepareFolder() throws {
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        } catch {
            throw MacWorkspaceError("cannot create the folder for output files \(folder): \(error.localizedDescription)")
        }
        guard all.isEmpty else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".txt") {
            let file = "\(folder)/\(name)"
            if let info = MacWorkspaceFolder.info(file, link: true), info.kind == .file, info.modified < Date().timeIntervalSince1970 - 86_400 { unlink(file) }
        }
    }

    private final class Command: @unchecked Sendable {
        private struct End {
            var exitCode: Int32?
            var timedOut: Bool
            var stopped: Bool
            var after: TimeInterval
        }

        let id: String
        let conversation: String
        let text: String
        let file: String
        let root: String
        private let output: MacOutputFile
        private let started = MacProcessRunner.now()
        private let ending = MacCancelToken()
        private let condition = NSCondition()
        private var end: End?
        /// Until all of it is seen to have ended.
        private var left: MacLeftProcesses?

        init(id: String, conversation: String, text: String, file: String, root: String, output: MacOutputFile) {
            (self.id, self.conversation, self.text, self.file, self.root, self.output) = (id, conversation, text, file, root, output)
        }

        var isRunning: Bool {
            condition.lock()
            defer { condition.unlock() }
            return end == nil
        }

        /// Also when only what it started goes on.
        var isAlive: Bool {
            condition.lock()
            let (end, left) = (end, left)
            condition.unlock()
            guard end != nil else { return true }
            guard let left else { return false }
            guard left.isEmpty else { return true }
            condition.lock()
            self.left = nil
            condition.unlock()
            return false
        }

        /// Reads its output and waits for its end, on a thread of its own.
        func follow(_ child: MacChildProcess, _ line: MacProcessRunner.Command) {
            let thread = Thread { [self] in
                let run = try? MacProcessRunner.follow(child, line, cancel: ending) { [output] in output.add($0) }
                for note in run?.notes ?? [] { output.add(Data("\n[\(note)]\n".utf8)) }
                output.finish()
                let left = child.left
                condition.lock()
                self.left = left
                end = End(exitCode: run?.exitCode, timedOut: run?.timedOut == true, stopped: run?.cancelled == true, after: MacProcessRunner.now() - started)
                condition.broadcast()
                condition.unlock()
                // it came when the command was just over
                if ending.isCancelled { left.stop() }
            }
            thread.name = "dev.leash.workspace.command"
            thread.qualityOfService = .utility
            thread.start()
        }

        func stop() {
            ending.cancel()
            condition.lock()
            let left = left
            condition.unlock()
            left?.stop()
        }

        /// `forWhatItLeft`: also for the end of that.
        func wait(_ seconds: TimeInterval, forWhatItLeft: Bool = false, cancel: MacCancelToken) throws {
            let until = MacProcessRunner.now() + seconds
            try waitForEnd(until, cancel)
            while forWhatItLeft, isAlive, MacProcessRunner.now() < until {
                if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
                usleep(20_000)
            }
        }

        private func waitForEnd(_ until: TimeInterval, _ cancel: MacCancelToken) throws {
            condition.lock()
            defer { condition.unlock() }
            while end == nil {
                if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
                let left = until - MacProcessRunner.now()
                guard left > 0 else { return }
                _ = condition.wait(until: Date(timeIntervalSinceNow: min(left, 0.2)))
            }
        }

        func state(_ maxBytes: Int) -> WorkspaceCommandState {
            condition.lock()
            let end = end
            condition.unlock()
            let (lines, leftOut) = output.counts
            return WorkspaceCommandState(
                id: id, outputFile: file, running: end == nil, exitCode: end?.exitCode, timedOut: end?.timedOut == true, stopped: end?.stopped == true,
                runMs: ((end?.after ?? MacProcessRunner.now() - started) * 1000).rounded(), lines: lines,
                tail: output.end(min(max(0, maxBytes), MacOutputFile.recentBytes)), leftOut: leftOut
            )
        }
    }
}
