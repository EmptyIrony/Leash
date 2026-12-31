import Darwin
import Foundation

/// The PATH the user has in a terminal. An app started from the Dock gets a bare one, without Homebrew, nvm, fnm or asdf:
/// those are added by the files of an interactive shell, so one is asked, once, when a command first needs it.
final class MacToolPath: @unchecked Sendable {
    static let user = MacToolPath(home: .user)

    private let home: MacLocalHome
    private let base: [String: String]
    private let shell: String?
    private let lock = NSLock()
    private var known: [String]?

    /// `shell`: the login shell; nil asks nobody.
    init(home: MacLocalHome, base: [String: String] = ProcessInfo.processInfo.environment, shell: String? = MacToolPath.loginShell()) {
        self.home = home
        self.base = base
        self.shell = shell
    }

    static func loginShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        return String(cString: shell)
    }

    /// The app's own environment with that PATH, and `extra` over it. Can block for some seconds the first time.
    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var environment = base
        environment["PATH"] = folders().joined(separator: ":")
        return environment.merging(extra) { $1 }
    }

    var homePath: String { home.path }

    /// Where `command` is; nil when no folder of the PATH has it.
    func find(_ command: String) -> String? {
        if command.contains("/") { return home.expandTilde(command) }
        return folders().map { "\($0)/\(command)" }.first { FileManager.default.isExecutableFile(atPath: $0) && !MacPath.isFolder($0) }
    }

    /// Asks the shell again next time (something was installed).
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        known = nil
    }

    func folders() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let known { return known }
        let own = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        let usual = [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen: Set<String> = []
        let all = (askShell() + own + usual).filter { $0.hasPrefix("/") && seen.insert($0).inserted }
        known = all
        return all
    }

    private func askShell() -> [String] {
        guard let shell, FileManager.default.isExecutableFile(atPath: shell) else { return [] }
        let (start, end) = ("__LEASH_PATH__", "__LEASH_END__")
        var environment = base
        environment["TERM"] = "dumb"
        environment["DISABLE_AUTO_UPDATE"] = "true"
        let command = MacProcessRunner.Command(
            executable: shell, arguments: ["-ilc", "printf '\(start)%s\(end)' \"$PATH\""],
            directory: MacPath.isFolder(home.path) ? home.path : "/", environment: environment, timeout: 5
        )
        guard let text = try? MacProcessRunner.run(command, cancel: MacCancelToken()).stdout.text,
              let from = text.range(of: start), let to = text.range(of: end, range: from.upperBound..<text.endIndex) else { return [] }
        return text[from.upperBound..<to.lowerBound].split(separator: ":").map(String.init)
    }
}
