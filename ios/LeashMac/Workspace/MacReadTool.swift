import Foundation

/// Read: lines of a text file, or a picture. An answer that leaves something out says so: an agent takes silence for "that
/// was all".
enum MacReadTool {
    /// What the model takes of one picture is about 5 MB of base64.
    private static let maxImageBytes = 3_500_000

    static func read(_ path: String, _ args: WorkspaceReadArgs) throws -> WorkspaceReadResult {
        let name = args.filePath
        guard let info = MacWorkspaceFolder.info(path) else { throw MacWorkspaceError("File does not exist: \(name)") }
        if info.kind == .folder { throw MacWorkspaceError("\(name) is a directory, not a file. Use Glob, or ls through Bash, to see what is in it.") }
        guard info.kind == .file else { throw MacWorkspaceError("Cannot read \(name): not a regular file") }
        try MacWorkspaceFolder.checkIsHere(info, name)
        do {
            let reader = try MacLineReader(path)
            if let type = imageType(reader.head) {
                guard info.size <= maxImageBytes else {
                    throw MacWorkspaceError("\(name) is an image of \(info.size) bytes, too large to look at (limit \(maxImageBytes)). Make a smaller copy of it with a command and read that.")
                }
                let data = try Data(contentsOf: URL(fileURLWithPath: path)).base64EncodedString()
                return WorkspaceReadResult(text: "", lines: 0, totalLines: nil, more: false, image: WorkspaceImage(mimeType: type, data: data))
            }
            guard info.size <= MacWorkspaceFolder.maxFileBytes else {
                throw MacWorkspaceError("File is too large to read (\(info.size) bytes; limit \(MacWorkspaceFolder.maxFileBytes) bytes). Use Grep, or a command that prints a part of it.")
            }
            if reader.isBinary { throw MacWorkspaceError("Refusing to read binary file: \(name)") }
            return try lines(reader, args)
        } catch let error as MacWorkspaceError where error.message.contains(name) || error.message.hasPrefix("File is too large") {
            throw error
        } catch {
            throw MacWorkspaceError("cannot read \(name): \(error.localizedDescription)")
        }
    }

    private static func lines(_ reader: MacLineReader, _ args: WorkspaceReadArgs) throws -> WorkspaceReadResult {
        var out: [String] = []
        var bytes = 0
        var number = 0
        while let line = try reader.next(cap: max(0, args.maxBytes)) {
            number += 1
            if number < args.offset { continue }
            bytes += line.bytes.count + 1
            if line.truncated || out.count >= args.limit || bytes > args.maxBytes {
                return WorkspaceReadResult(text: out.joined(separator: "\n"), lines: out.count, totalLines: nil, more: true, image: nil)
            }
            out.append(line.text)
        }
        return WorkspaceReadResult(text: out.joined(separator: "\n"), lines: out.count, totalLines: number, more: false, image: nil)
    }

    private static func imageType(_ head: [UInt8]) -> String? {
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if head.starts(with: Array("RIFF".utf8)), head.dropFirst(8).starts(with: Array("WEBP".utf8)) { return "image/webp" }
        return nil
    }
}
