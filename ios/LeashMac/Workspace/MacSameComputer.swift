import Foundation

/// Shows the bridge that this app runs on its computer, as the same user. The bridge puts a word into a file that only this
/// user can read here, and asks what is in it (bridge-rs/src/workspace/own.rs). The folder is fixed and this Mac itself
/// says where it is; the bridge names only the file, and nothing but such a word is ever given away.
struct MacSameComputer: Sendable {
    /// Where macOS keeps this user's temporary files, on the Mac's own disk. Nil when it does not say.
    let userFolder: String?

    /// As in own.rs.
    static let folder = "dev.leash.same-computer"
    /// One text for everything that can be wrong: the answer says nothing about what is on this Mac.
    static let refusal = MacWorkspaceError("There is no such word on this computer.")

    static let user = MacSameComputer(userFolder: {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 1, length <= buffer.count else { return nil }
        return String(cString: buffer)
    }())

    func word(_ id: String) throws -> String {
        guard let userFolder, Self.isHex(id.utf8, 32) else { throw Self.refusal }
        let folder = userFolder + "/" + Self.folder
        var info = stat()
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, Self.isOurs(info) else { throw Self.refusal }
        let file = open(folder + "/" + id, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Self.refusal }
        defer { close(file) }
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Self.isOurs(info), info.st_size == 64 else { throw Self.refusal }
        var bytes = [UInt8](repeating: 0, count: 64)
        guard read(file, &bytes, 64) == 64, Self.isHex(bytes, 64) else { throw Self.refusal }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// This user's, and closed to everyone else.
    private static func isOurs(_ info: stat) -> Bool { info.st_uid == getuid() && info.st_mode & 0o077 == 0 }

    private static func isHex(_ text: some Collection<UInt8>, _ count: Int) -> Bool {
        text.count == count && text.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
