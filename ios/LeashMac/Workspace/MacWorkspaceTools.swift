import Foundation

/// The tools an agent has in a workspace. The bridge has checked the arguments and words the answers (bridge-rs/src/workspace),
/// so that an agent finds the same tools on every computer.
struct MacWorkspaceTools {
    let folder: MacWorkspaceFolder
    let locks: MacPathLocks
    let shell: MacWorkspaceShell
    let commands: MacBackgroundCommands
    let cancel: MacCancelToken

    func run(_ call: WorkspaceToolPayload) throws -> String {
        switch call.tool {
        case .read:
            let args = try given(call.read)
            // the output of a command is outside of the root
            return try answer(MacReadTool.read(commands.file(args.filePath, of: call.conversation) ?? folder.existing(args.filePath), args))
        case .write:
            let args = try given(call.write)
            return try answer(write(args.filePath, args.content))
        case .edit: return try answer(edit(given(call.edit)))
        case .glob: return try answer(MacSearchTools(folder: folder, cancel: cancel).glob(given(call.glob)))
        case .grep: return try answer(MacSearchTools(folder: folder, cancel: cancel).grep(given(call.grep)))
        case .bash:
            let args = try given(call.bash)
            if args.background { return try answer(commands.start(args, conversation: call.conversation, in: folder.root, shell: shell, cancel: cancel)) }
            return try answer(shell.bash(args, in: folder.root, cancel: cancel))
        case .commandOutput: return try answer(commands.look(given(call.command), conversation: call.conversation, cancel: cancel))
        case .stopCommand: return try answer(commands.stop(given(call.command), conversation: call.conversation, cancel: cancel))
        }
    }

    private func given<T>(_ args: T?) throws -> T {
        guard let args else { throw MacWorkspaceError("the call has no arguments") }
        return args
    }

    private func answer<T: Encodable>(_ result: T) throws -> String { String(decoding: try JSONEncoder().encode(result), as: UTF8.self) }

    private func write(_ input: String, _ content: String) throws -> WorkspaceChangeResult {
        try locks.withLock(try folder.resolve(input)) {
            // again, now that nobody else changes it: a link may have been put there meanwhile
            let path = try folder.resolve(input)
            let old = MacWorkspaceFolder.info(path)
            if old?.kind == .folder { throw MacWorkspaceError("Cannot write to a directory: \(input)") }
            guard old == nil || old?.kind == .file else { throw MacWorkspaceError("Cannot write \(input): not a regular file") }
            do {
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            } catch {
                throw MacWorkspaceError("cannot create parent directory for \(input): \(error.localizedDescription)")
            }
            try MacWorkspaceFolder.write(Data(content.utf8), to: try folder.resolve(input))
            return WorkspaceChangeResult(created: old == nil, replaced: 0, warning: nil)
        }
    }

    private func edit(_ args: WorkspaceEditArgs) throws -> WorkspaceChangeResult {
        let input = args.filePath
        if args.oldString.isEmpty {
            if let old = MacWorkspaceFolder.info(try folder.resolve(input)), old.kind != .file || old.size > 0 {
                throw MacWorkspaceError("Cannot create new file - file already exists.")
            }
            return try write(input, args.newString)
        }
        return try locks.withLock(try folder.existing(input)) {
            let path = try folder.existing(input)
            guard let info = MacWorkspaceFolder.info(path) else { throw MacWorkspaceError("File does not exist: \(input)") }
            if info.kind == .folder { throw MacWorkspaceError("Cannot edit directory as file: \(input)") }
            guard info.kind == .file else { throw MacWorkspaceError("Cannot edit \(input): not a regular file") }
            guard info.size <= MacWorkspaceFolder.maxFileBytes else {
                throw MacWorkspaceError("Cannot edit \(input): file is too large (\(info.size) bytes; limit \(MacWorkspaceFolder.maxFileBytes) bytes)")
            }
            try MacWorkspaceFolder.checkIsHere(info, input)
            let original: [UInt8]
            do { original = Array(try Data(contentsOf: URL(fileURLWithPath: path))) } catch {
                throw MacWorkspaceError("cannot edit \(input): \(error.localizedDescription)")
            }
            guard String(validating: original, as: UTF8.self) != nil else { throw MacWorkspaceError("Cannot edit \(input): it is not UTF-8 text") }
            let places = MacTextEdit.places(of: Array(args.oldString.utf8), in: original)
            if places.isEmpty { throw MacWorkspaceError("String to replace not found in file.\nString: \(args.oldString)") }
            guard places.count == 1 || args.replaceAll else {
                throw MacWorkspaceError("Found \(places.count) matches of the string to replace, but replace_all is false. To replace all occurrences, set replace_all to true. "
                    + "To replace only one occurrence, please provide more context to uniquely identify the instance.\nString: \(args.oldString)")
            }
            try MacWorkspaceFolder.write(Data(MacTextEdit.replace(places, in: original, with: Array(args.newString.utf8))), to: path)
            return WorkspaceChangeResult(created: false, replaced: places.count, warning: nil)
        }
    }
}
