import SwiftUI

// How the Mac asks the user an agent's question (ACP elicitation: AskUserQuestion, ask_question, MCP forms).
// Docked above the composer, a question that needs a sheet is one compact bar (what is asked, Skip, Answer…); one
// pick-from-a-few question is answered in place. The sheet uses the Mac sheets' chrome (MacSheetChrome) and reads in
// order: each question's title and text, then its choices. Esc and × only close it, keeping the draft; Skip declines.

/// The docked question: the glass stays put while the next request replaces this one inside it.
struct MacQuestionTray: View {
    let request: PendingRequest
    var index = 1
    var total = 1
    var showsAgent = true

    var body: some View {
        let inline = ElicitationSpec(request).fitsTray
        VStack(alignment: .leading, spacing: 6) {
            if showsAgent, let a = request.subagent { SubagentAttribution(agent: a, rootSessionId: request.sessionId) }
            RequestSwap(current: request.key) {
                MacQuestionRequestBody(request: request, index: index, total: total)
                    .swapped(as: request.key, with: Motion.tray)
            }
        }
        .padding(.horizontal, inline ? 12 : 14)
        .padding(.vertical, inline ? 12 : 10)
        .macDockedCard()   // clips to the tray's shape itself
        .animation(Motion.layout, value: request.key)
    }
}

/// One request's tray content; its answers and its sheet belong to that request only.
struct MacQuestionRequestBody: View {
    @Environment(AppModel.self) private var model
    let request: PendingRequest
    let index: Int
    let total: Int
    @State private var answers = ElicitationAnswers()
    /// The open sheet, carrying the field it puts the cursor in ("Other answer…"): one value, so the sheet never
    /// opens with the focus of an earlier body pass.
    @State private var sheet: SheetRequest?

    private struct SheetRequest: Identifiable {
        let id = UUID()
        let focus: String?
    }

    var body: some View {
        let spec = ElicitationSpec(request)
        Group {
            if spec.fitsTray { inline(spec) } else { compact(spec) }
        }
        .sheet(item: $sheet) { s in
            MacQuestionSheet(spec: spec, answers: answers, initialFocusField: s.focus, submit: { submit(spec) }, skip: skip)
        }
    }

    // MARK: Compact bar (the sheet answers)

    private func compact(_ spec: ElicitationSpec) -> some View {
        let answered = answers.answeredCount(in: spec)
        return HStack(alignment: .center, spacing: 12) {
            Button { open(nil) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Image(systemName: "questionmark.bubble.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.accent)
                        Text("Agent asks")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        statusPill(answered: answered, count: spec.questions.count)
                        RequestCounter(index: index, total: total)
                    }
                    if let line = previewLine(spec) {
                        line
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(spec.questions.count > 1 ? 1 : 2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))
            .help(Text("Open in full view"))
            Button(action: skip) { Text("Skip").trayButtonWidth() }
                .buttonStyle(.bordered)
            Button { open(nil) } label: {
                (answered > 0 ? Text("Continue…") : Text("Answer…")).bold().trayButtonWidth()
            }
            .buttonStyle(.borderedProminent)
        }
        .controlSize(.regular)
    }

    @ViewBuilder private func statusPill(answered: Int, count: Int) -> some View {
        if count > 0 {
            let done = answered > 0
            Group {
                if done { Text("\(answered)/\(count) answered") } else if count == 1 { Text("1 question") } else { Text("\(count) questions") }
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(done ? Theme.accent : Theme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(done ? Theme.accent.opacity(0.10) : Theme.bgSunken, in: .capsule)
            .overlay { if !done { Capsule().strokeBorder(Theme.hairline) } }
            .contentTransition(.numericText())
            .animation(Motion.quick, value: answered)
        }
    }

    /// Several questions: their titles in a row. One: what it asks, in at most two lines.
    private func previewLine(_ spec: ElicitationSpec) -> Text? {
        let qs = spec.questions
        if qs.count > 1 {
            return Text(verbatim: qs.map(\.title).joined(separator: " · "))
        }
        let candidates = [qs.first?.detail, spec.message, qs.first?.title]
        guard let s = candidates.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) else { return nil }
        return Text(MarkdownView.inline(s, size: 12))
    }

    // MARK: Inline question (answered in place)

    private func inline(_ spec: ElicitationSpec) -> some View {
        let q = spec.questions.first
        let title = Self.trimmed(q?.title)
        let titled = spec.url == nil && title != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.accent)
                Group { if titled, let title { Text(verbatim: title) } else { Text("Agent asks") } }
                    .font(Theme.MacFont.trayTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                RequestCounter(index: index, total: total)
                if spec.url == nil {
                    Button { open(nil) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .macHover(cornerRadius: 5)
                    .help(Text("Open in full view"))
                    .accessibilityLabel(Text("Open in full view"))
                }
            }
            if let prompt = inlinePrompt(spec, title: titled ? title : nil) {
                Text(MarkdownView.inline(prompt, size: 12.5))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = spec.url {
                Link(destination: url) { Label(url.absoluteString, systemImage: "safari").lineLimit(1).truncationMode(.middle) }
                    .font(Theme.MacFont.trayDetail)
            } else if let q, let choices = Self.choices(q) {
                ViewThatFits(in: .vertical) {
                    OptionList(question: q, choices: choices, answers: answers)
                    ScrollView { OptionList(question: q, choices: choices, answers: answers) }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .frame(maxHeight: 220)
            }
            inlineActions(spec, question: q)
        }
    }

    /// The question's text under its title: its description, else the request's message, never the title again.
    private func inlinePrompt(_ spec: ElicitationSpec, title: String?) -> String? {
        let detail = Self.trimmed(spec.questions.first?.detail)
        let message = Self.trimmed(spec.message)
        let picks = title == nil ? [message, detail] : [detail, message]
        return picks.compactMap { $0 }.first { Self.normalized($0) != title.map(Self.normalized) }
    }

    private func inlineActions(_ spec: ElicitationSpec, question q: ElicitationSpec.Field?) -> some View {
        HStack(spacing: 8) {
            if spec.url == nil, let q, let custom = spec.custom(for: q) {
                Button { open(custom.name) } label: {
                    Label("Other answer…", systemImage: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable(scale: 1))
                .macHover(cornerRadius: 6)
            }
            Spacer(minLength: 8)
            if spec.url != nil {
                Button(role: .destructive) { model.answerElicitation(request, action: "decline") } label: { Text("Decline").trayButtonWidth() }
                    .buttonStyle(.bordered)
                Button { model.answerElicitation(request, action: "accept") } label: { Text("Done").bold().trayButtonWidth() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: skip) { Text("Skip").trayButtonWidth() }
                    .buttonStyle(.bordered)
                Button { submit(spec) } label: { Text("Submit").bold().trayButtonWidth() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!answers.hasAnswer)
            }
        }
        .controlSize(.regular)
    }

    // MARK: Actions

    private func open(_ focus: String?) {
        sheet = SheetRequest(focus: focus)
    }

    private func submit(_ spec: ElicitationSpec) {
        sheet = nil
        model.answerElicitation(request, action: "accept", content: answers.content(spec))
    }

    private func skip() {
        sheet = nil
        model.answerElicitation(request, action: "decline")
    }

    // MARK: Text

    static func choices(_ q: ElicitationSpec.Field) -> [ElicitationSpec.Choice]? {
        switch q.kind {
        case .single(let c), .multi(let c): return c
        default: return nil
        }
    }

    static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
