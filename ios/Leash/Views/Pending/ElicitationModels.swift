import Foundation
import Observation

/// An ACP form elicitation (Claude's AskUserQuestion, agy's ask_question, MCP forms), parsed once.
struct ElicitationSpec {
    struct Choice: Identifiable, Hashable { let value: String; let title: String; let detail: String?; var id: String { value } }
    enum Kind { case single([Choice]), multi([Choice]), text, number, bool }
    struct Field: Identifiable {
        let name: String
        let title: String
        let detail: String?
        let kind: Kind
        let defaultValue: JSON?
        /// "question_0_custom" is question_0's free-text "Other" answer (claude-agent-acp's convention).
        let customFor: String?
        var id: String { name }
    }

    let fields: [Field]
    let message: String?
    let url: URL?

    init(_ request: PendingRequest) {
        let p = request.params
        message = p["message"]?.string
        url = p["mode"]?.string == "url" ? p["url"]?.string.flatMap { URL(string: $0) } : nil
        let schema = p["requestedSchema"] ?? .null
        let props = schema["properties"]?.object ?? [:]
        let req = Set((schema["required"]?.array ?? []).compactMap { $0.string })
        let names = props.keys.sorted { a, b in
            let ra = req.contains(a), rb = req.contains(b)
            return ra != rb ? ra : a.localizedStandardCompare(b) == .orderedAscending
        }
        fields = names.map { name -> Field in
            let f = props[name] ?? .null
            let kind: Kind
            switch f["type"]?.string {
            case "boolean": kind = .bool
            case "number", "integer": kind = .number
            case "array": kind = .multi(Self.choices(f["items"] ?? .null))
            default:
                let c = Self.choices(f)
                kind = c.isEmpty ? .text : .single(c)
            }
            let base = name.hasSuffix("_custom") ? String(name.dropLast("_custom".count)) : nil
            return Field(name: name, title: f["title"]?.string ?? name, detail: f["description"]?.string, kind: kind,
                         defaultValue: f["default"], customFor: base.flatMap { props[$0] != nil ? $0 : nil })
        }
    }

    private static func choices(_ p: JSON) -> [Choice] {
        if let one = p["oneOf"]?.array ?? p["anyOf"]?.array {
            return one.compactMap { o in
                guard let v = o["const"]?.string else { return nil }
                return Choice(value: v, title: o["title"]?.string ?? v, detail: o["description"]?.string)
            }
        }
        return (p["enum"]?.array ?? []).compactMap { j in j.string.map { Choice(value: $0, title: $0, detail: nil) } }
    }

    var questions: [Field] { fields.filter { $0.customFor == nil } }
    func custom(for f: Field) -> Field? { fields.first { $0.customFor == f.name } }

    /// One pick-from-a-few question without typing fits the tray; anything bigger opens a sheet (HIG: keep inline
    /// UI short, use a sheet for multi-step input and the keyboard).
    var fitsTray: Bool {
        guard url == nil, questions.count == 1, let q = questions.first else { return url != nil }
        switch q.kind {
        case .single(let c), .multi(let c): return c.count <= 4
        default: return false
        }
    }
}

/// Answers being filled in, shared by the tray and the sheet.
@Observable
final class ElicitationAnswers {
    var values: [String: JSON] = [:]
    var multi: [String: Set<String>] = [:]

    func isSelected(_ f: ElicitationSpec.Field, _ c: ElicitationSpec.Choice) -> Bool {
        if case .multi = f.kind { return multi[f.name, default: []].contains(c.value) }
        return (values[f.name]?.string ?? f.defaultValue?.string) == c.value
    }

    func toggle(_ f: ElicitationSpec.Field, _ c: ElicitationSpec.Choice) {
        if case .multi = f.kind {
            var s = multi[f.name, default: []]
            if s.contains(c.value) { s.remove(c.value) } else { s.insert(c.value) }
            multi[f.name] = s
        } else {
            values[f.name] = isSelected(f, c) ? nil : .string(c.value)
        }
    }

    var hasAnswer: Bool { values.values.contains { !$0.isNull && $0.string != "" } || multi.values.contains { !$0.isEmpty } }

    /// A question counts as answered once it has a pick, a non-blank text, a number or an explicit switch, or text in
    /// its "Other" field.
    func isAnswered(_ q: ElicitationSpec.Field, in spec: ElicitationSpec) -> Bool {
        func filled(_ j: JSON?) -> Bool {
            guard let j, !j.isNull else { return false }
            if let s = j.string { return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return true
        }
        if case .multi = q.kind, !multi[q.name, default: []].isEmpty { return true }
        if filled(values[q.name]) { return true }
        if let c = spec.custom(for: q), filled(values[c.name]) { return true }
        return false
    }

    func answeredCount(in spec: ElicitationSpec) -> Int {
        spec.questions.filter { isAnswered($0, in: spec) }.count
    }

    /// Something would be sent: an answer, a field's default, or only switches (off is an answer too).
    func canSubmit(_ spec: ElicitationSpec) -> Bool {
        if answeredCount(in: spec) > 0 { return true }
        if spec.fields.contains(where: { !($0.defaultValue?.isNull ?? true) }) { return true }
        return !spec.questions.isEmpty && spec.questions.allSatisfy { if case .bool = $0.kind { return true }; return false }
    }

    func content(_ spec: ElicitationSpec) -> [String: JSON] {
        var content = values.filter { !$0.value.isNull && $0.value.string != "" }
        for (k, s) in multi where !s.isEmpty { content[k] = .array(s.sorted().map { .string($0) }) }
        for f in spec.fields where content[f.name] == nil {
            if let d = f.defaultValue, !d.isNull { content[f.name] = d }
        }
        return content
    }
}
