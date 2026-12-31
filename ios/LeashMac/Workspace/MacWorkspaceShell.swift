import Foundation

/// The user's shell, started like a login shell in a folder.
struct MacWorkspaceShell: Sendable {
    /// "auto", "zsh" or "bash".
    var preference = "auto"
    var path: MacToolPath

    var program: String {
        let wanted = preference == "bash" ? "/bin/bash" : "/bin/zsh"
        return FileManager.default.isExecutableFile(atPath: wanted) ? wanted : "/bin/sh"
    }

    func command(_ text: String, in folder: String, timeout: TimeInterval) -> MacProcessRunner.Command {
        .init(executable: program, arguments: ["-lc", text], directory: folder, environment: path.environment(), timeout: timeout)
    }

    /// Bash: stdout and stderr as one text, with the start and the end of a long one.
    func bash(_ args: WorkspaceBashArgs, in folder: String, cancel: MacCancelToken) throws -> WorkspaceBashResult {
        var command = command(args.command, in: folder, timeout: args.timeoutMs / 1000)
        command.mergesErrors = true
        var captured = MacCapturedOutput(cap: min(max(1, args.maxBytes), 4 * 1024 * 1024))
        let run = try MacProcessRunner.run(command, cancel: cancel) { captured.add($0) }
        if run.cancelled { throw MacWorkspaceError("cancelled") }
        for note in run.notes { captured.add(Data("\n[\(note)]".utf8)) }
        return captured.result(exitCode: run.exitCode, timedOut: run.timedOut)
    }
}
