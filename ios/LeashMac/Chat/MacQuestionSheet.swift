import SwiftUI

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
