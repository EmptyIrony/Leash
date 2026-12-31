import Foundation

/// The multi-line text fields of the MCP server editor, and what they stand for: an argument, variable or header per line.
/// A field that was not touched gives back exactly what was saved, also a value with a line break in it.
enum MacMcpServerForm {
    static func text(args: [String]) -> String { args.joined(separator: "\n") }
    static func text(env: [String: String]) -> String { env.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "\n") }
    static func text(headers: [String: String]) -> String { headers.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n") }

    static func args(_ text: String, was: [String]) -> [String] {
        text == self.text(args: was) ? was : lines(text)
    }

    static func env(_ text: String, was: [String: String]) -> [String: String] {
        text == self.text(env: was) ? was : pairs(text, "=")
    }

    static func headers(_ text: String, was: [String: String]) -> [String: String] {
        text == self.text(headers: was) ? was : pairs(text, ":")
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func pairs(_ text: String, _ separator: Character) -> [String: String] {
        var found: [String: String] = [:]
        for line in lines(text) {
            guard let at = line.firstIndex(of: separator) else { continue }
            let key = line[..<at].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { found[key] = line[line.index(after: at)...].trimmingCharacters(in: .whitespaces) }
        }
        return found
    }
}
