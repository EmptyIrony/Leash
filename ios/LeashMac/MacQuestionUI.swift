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
private struct MacQuestionRequestBody: View {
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

// MARK: - Sheet

/// Every question at once: question-first cards, choices to click, a box for "Other", Cmd-Return to submit.
struct MacQuestionSheet: View {
    let spec: ElicitationSpec
    @Bindable var answers: ElicitationAnswers
    var initialFocusField: String? = nil
    let submit: () -> Void
    let skip: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: String?
    @State private var contentHeight: CGFloat = 0

    private typealias Field = ElicitationSpec.Field

    var body: some View {
        let count = spec.questions.count
        VStack(spacing: 0) {
            // Esc and × close without answering: the draft stays in `answers` for when the sheet opens again
            MacSheetHeader("Agent asks", cancelShortcut: true, close: { dismiss() }, accessory: {
                if count > 1 { progressPill(answered: answers.answeredCount(in: spec), count: count) }
            }) {
                if count > 1 {
                    Text("Answer \(count) questions so the agent can continue")
                } else {
                    Text("Choose an option or write a reply to continue")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let msg = contextMessage {
                        Text(MarkdownView.inline(msg, size: 12.5))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .macSheetSunken()
                    }
                    ForEach(Array(spec.questions.enumerated()), id: \.element.id) { i, q in
                        questionCard(q, number: i + 1, count: count)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 18)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if abs(h - contentHeight) > 0.5 { contentHeight = h }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .frame(height: bodyHeight)
            MacSheetFooter {
                Text("Esc to close · ⌘Return to submit")
            } actions: {
                // an explicit decline: no shortcut, so Esc can never skip by accident
                Button("Skip", action: skip)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                // Cmd-Return: bare Return types a new line in the multi-line fields
                Button("Submit", action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!answers.canSubmit(spec))
            }
        }
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bgBase)
        .task { if let f = initialFocusField { focusedField = f } }
    }

    // MARK: Size

    private var bodyHeight: CGFloat {
        let measured = contentHeight > 0 ? contentHeight : estimatedHeight
        return min(max(measured, 240), 600)
    }

    /// A first guess so the sheet opens near its size before the content is measured.
    private var estimatedHeight: CGFloat {
        let cards = spec.questions.reduce(CGFloat(0)) { sum, q in
            var h: CGFloat = 28 + 20   // padding, title row
            if let d = prompt(for: q) {
                let lines = Self.estimatedLines(d, unitsPerLine: 74)
                h += 10 + lines * 19
            }
            switch q.kind {
            case .single(let c), .multi(let c):
                let rows: CGFloat = c.reduce(CGFloat(0)) { total, choice in
                    if let detail = choice.detail, !detail.isEmpty {
                        let dLines = Self.estimatedLines(detail, unitsPerLine: 72)
                        return total + 38 + dLines * 16
                    }
                    return total + 36
                }
                let gaps = CGFloat(max(0, c.count - 1)) * 6
                h += 10 + rows + gaps
            case .text: h += 10 + 78
            case .number: h += 10 + 34
            case .bool: break
            }
            if spec.custom(for: q) != nil { h += 12 + 36 }
            return sum + h
        }
        let gaps = CGFloat(max(0, spec.questions.count - 1)) * 12
        var context: CGFloat = 0
        if let msg = contextMessage {
            let lines = Self.estimatedLines(msg, unitsPerLine: 78)
            context = 30 + lines * 17
        }
        return cards + gaps + context + 20
    }

    /// Approximate wrapped line count; wide/CJK characters count as two Latin units.
    private static func estimatedLines(_ text: String, unitsPerLine: Int) -> CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { sum, line in
            let units = line.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E7F ? 2 : 1) }
            return sum + max(1, (units + unitsPerLine - 1) / unitsPerLine)
        }
        return CGFloat(max(1, lines))
    }

    // MARK: Header

    private func progressPill(answered: Int, count: Int) -> some View {
        let done = answered == count
        return Text("\(answered)/\(count) answered")
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(done ? Theme.success : Theme.textSecondary)
            .contentTransition(.numericText())
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(done ? Theme.success.opacity(0.11) : Theme.bgSunken, in: .capsule)
            .overlay { if !done { Capsule().strokeBorder(Theme.hairline) } }
            .frame(height: 26)   // centred on the close button
            .animation(Motion.quick, value: answered)
    }

    // MARK: Text dedup

    /// The request's message above the cards, unless it only repeats a question (or, with one question and no
    /// description, it is shown inside that question's card instead).
    private var contextMessage: String? {
        guard let msg = MacQuestionRequestBody.trimmed(spec.message) else { return nil }
        let m = MacQuestionRequestBody.normalized(msg)
        let qs = spec.questions
        func same(_ s: String?) -> Bool { s.map { MacQuestionRequestBody.normalized($0) == m } ?? false }
        if qs.contains(where: { same($0.title) || same($0.detail) }) { return nil }
        if qs.count == 1, MacQuestionRequestBody.trimmed(qs[0].detail) == nil { return nil }
        // a message that is just every question's description strung together
        if qs.count > 1, qs.allSatisfy({ q in MacQuestionRequestBody.trimmed(q.detail).map { msg.contains($0) } ?? false }) { return nil }
        return msg
    }

    /// What a question asks, under its title: its description, or (one question without one) the request's message.
    private func prompt(for q: Field) -> String? {
        let title = MacQuestionRequestBody.normalized(q.title)
        if let d = MacQuestionRequestBody.trimmed(q.detail), MacQuestionRequestBody.normalized(d) != title { return d }
        if spec.questions.count == 1, MacQuestionRequestBody.trimmed(q.detail) == nil,
           let msg = MacQuestionRequestBody.trimmed(spec.message), MacQuestionRequestBody.normalized(msg) != title {
            return msg
        }
        return nil
    }

    // MARK: Question card

    private func questionCard(_ q: Field, number: Int, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                if count > 1 { numberBadge(number, answered: answers.isAnswered(q, in: spec)) }
                Text(verbatim: q.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if case .multi = q.kind {
                    Text("Multi-select")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.bgSunken, in: .capsule)
                        .overlay { Capsule().strokeBorder(Theme.hairline) }
                }
                if case .bool = q.kind {
                    Toggle(isOn: boolBinding(q)) { Text(verbatim: q.title) }
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }
            if let p = prompt(for: q) {
                Text(MarkdownView.inline(p, size: 13))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            control(q)
            if let c = spec.custom(for: q) {
                customBox(c).padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macSheetRaised()
    }

    private func numberBadge(_ n: Int, answered: Bool) -> some View {
        ZStack {
            Circle().fill(answered ? Theme.accent : Theme.bgSunken)
            if !answered { Circle().strokeBorder(Theme.hairline) }
            Text(verbatim: "\(n)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(answered ? Color.white : Theme.textSecondary)
        }
        .frame(width: 20, height: 20)
        .animation(Motion.quick, value: answered)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func control(_ q: Field) -> some View {
        switch q.kind {
        case .single(let choices), .multi(let choices):
            let multi: Bool = { if case .multi = q.kind { return true }; return false }()
            VStack(spacing: 6) {
                ForEach(choices) { c in
                    MacQuestionChoiceRow(choice: c, multi: multi, selected: answers.isSelected(q, c)) {
                        withAnimation(Motion.quick) { answers.toggle(q, c) }
                    }
                }
            }
        case .text:
            let focused = focusedField == q.name
            TextField(q.title, text: textBinding(q), prompt: Text(verbatim: q.title), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(3...6)
                .focused($focusedField, equals: q.name)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .macSheetSunken(stroke: focused ? Theme.accent.opacity(0.65) : Theme.hairline)
                .contentShape(Rectangle())
                .onTapGesture { focusedField = q.name }
                .animation(Motion.quick, value: focused)
        case .number:
            let focused = focusedField == q.name
            TextField(q.title, text: numberBinding(q), prompt: Text(verbatim: q.title))
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13).monospacedDigit())
                .focused($focusedField, equals: q.name)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .macSheetSunken(stroke: focused ? Theme.accent.opacity(0.65) : Theme.hairline)
                .contentShape(Rectangle())
                .onTapGesture { focusedField = q.name }
                .animation(Motion.quick, value: focused)
        case .bool:
            EmptyView()   // the switch sits in the card's title row
        }
    }

    /// The free-text "Other" answer, a box of its own under the choices.
    private func customBox(_ c: Field) -> some View {
        let text = answers.values[c.name]?.string ?? ""
        let has = !text.isEmpty
        let focused = focusedField == c.name
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 12.5))
                .foregroundStyle(has || focused ? Theme.accent : Theme.textTertiary)
                .padding(.top, 2)
            TextField("Other answer (optional)", text: textBinding(c), prompt: Text("Other answer (optional)"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .focused($focusedField, equals: c.name)
            if has {
                Button { answers.values[c.name] = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .help(Text("Clear"))
                .accessibilityLabel(Text("Clear"))
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .macSheetSunken(stroke: focused || has ? Theme.accent.opacity(0.65) : Theme.hairline)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = c.name }
        .animation(Motion.quick, value: focused)
    }

    // MARK: Bindings

    private func textBinding(_ f: Field) -> Binding<String> {
        Binding(get: { answers.values[f.name]?.string ?? f.defaultValue?.string ?? "" }, set: { answers.values[f.name] = .string($0) })
    }

    private func numberBinding(_ f: Field) -> Binding<String> {
        Binding(get: { answers.values[f.name]?.double.map { String($0) } ?? "" },
                set: { answers.values[f.name] = Double($0).map { .number($0) } ?? .null })
    }

    private func boolBinding(_ f: Field) -> Binding<Bool> {
        Binding(get: { answers.values[f.name]?.bool ?? f.defaultValue?.bool ?? false }, set: { answers.values[f.name] = .bool($0) })
    }
}

/// One choice in the sheet: a card of its own (radio or checkbox symbol, title, description).
private struct MacQuestionChoiceRow: View {
    let choice: ElicitationSpec.Choice
    let multi: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square") : (selected ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(verbatim: choice.title)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let d = choice.detail, !d.isEmpty {
                        Text(verbatim: d)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background {
                if selected {
                    shape.fill(Theme.bgRaised).overlay { shape.fill(Theme.accent.opacity(0.09)) }
                } else {
                    shape.fill(Theme.bgSunken).overlay { shape.fill(Theme.textPrimary.opacity(hovered ? 0.04 : 0)) }
                }
            }
            .overlay {
                shape.strokeBorder(selected ? Theme.accent.opacity(0.70) : (hovered ? Theme.textPrimary.opacity(0.14) : Theme.hairline),
                                   lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.99))
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: selected)
        .animation(Motion.quick, value: hovered)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }
}
