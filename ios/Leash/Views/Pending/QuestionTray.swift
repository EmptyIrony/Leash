import SwiftUI

/// A question from the agent, docked above the composer in the same glass container as the composer.
/// Like `ApprovalTray`, the glass stays put while the next question replaces this one inside it.
struct QuestionTray: View {
    let request: PendingRequest
    var index = 1
    var total = 1
    var showsAgent = true

    var body: some View {
        #if os(macOS)
        // the Mac docks a compact bar (or a tightened inline question) and answers in its own sheet (LeashMac/MacQuestionUI)
        MacQuestionTray(request: request, index: index, total: total, showsAgent: showsAgent)
        #else
        VStack(alignment: .leading, spacing: 12) {
            if showsAgent, let a = request.subagent { SubagentAttribution(agent: a, rootSessionId: request.sessionId) }
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(Theme.accent)
                Text("Agent asks").font(TrayStyle.titleFont)
                Spacer(minLength: 4)
                RequestCounter(index: index, total: total)
            }
            RequestSwap(current: request.key) {
                QuestionRequestBody(request: request)
                    .swapped(as: request.key, with: Motion.tray)
            }
        }
        .requestTrayShell(key: request.key)
        #endif
    }
}

/// One question's content and actions; the answers and the sheet belong to that question only.
private struct QuestionRequestBody: View {
    @Environment(AppModel.self) private var model
    let request: PendingRequest
    @State private var answers = ElicitationAnswers()
    @State private var showSheet = false

    var body: some View {
        let spec = ElicitationSpec(request)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .vertical) {
                content(spec)
                ScrollView { content(spec) }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxHeight: 360)
            actions(spec)
        }
        .sheet(isPresented: $showSheet) {
            QuestionSheet(spec: spec, answers: answers, submit: { submit(spec) }, skip: skip)
        }
    }

    @ViewBuilder private func content(_ spec: ElicitationSpec) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let msg = spec.message { Text(MarkdownView.inline(msg)).font(.body).fixedSize(horizontal: false, vertical: true) }
            if let url = spec.url {
                #if os(macOS)
                Link(destination: url) { Label(url.absoluteString, systemImage: "safari").lineLimit(1).truncationMode(.middle) }.font(Theme.MacFont.trayDetail)
                #else
                Link(destination: url) { Label(url.absoluteString, systemImage: "safari").lineLimit(1).truncationMode(.middle) }.font(.footnote)
                #endif
            } else if spec.fitsTray, let q = spec.questions.first {
                if case .single(let choices) = q.kind { options(q, choices) }
                if case .multi(let choices) = q.kind { options(q, choices) }
                if spec.custom(for: q) != nil {
                    Button { showSheet = true } label: {
                        Label("Other answer…", systemImage: "square.and.pencil").font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: TrayStyle.rowMinHeight, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable(scale: 1))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 4)
                }
            } else {
                let n = spec.questions.count
                Text(n == 1 ? String(localized: "1 question") : String(localized: "\(n) questions"))
                    .font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func options(_ q: ElicitationSpec.Field, _ choices: [ElicitationSpec.Choice]) -> some View {
        OptionList(question: q, choices: choices, answers: answers)
    }

    @ViewBuilder private func actions(_ spec: ElicitationSpec) -> some View {
        HStack(spacing: 8) {
            #if os(macOS)
            Spacer(minLength: 0)
            #endif
            if spec.url != nil {
                Button(role: .destructive) { model.answerElicitation(request, action: "decline") } label: { Text("Decline").trayButtonWidth() }
                    .buttonStyle(.bordered)
                Button { model.answerElicitation(request, action: "accept") } label: { Text("Done").bold().trayButtonWidth() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: skip) { Text("Skip").trayButtonWidth() }.buttonStyle(.bordered)
                if spec.fitsTray {
                    Button { submit(spec) } label: { Text("Submit").bold().trayButtonWidth() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!answers.hasAnswer)
                } else {
                    Button { showSheet = true } label: { Text("Answer…").bold().trayButtonWidth() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .controlSize(.large)
    }

    private func submit(_ spec: ElicitationSpec) {
        showSheet = false
        model.answerElicitation(request, action: "accept", content: answers.content(spec))
    }

    private func skip() {
        showSheet = false
        model.answerElicitation(request, action: "decline")
    }
}

/// A question's choices in the tray. Owns the namespace the single-choice highlight slides in: one per list, so the
/// two copies `ViewThatFits` builds never share a matched-geometry id.
struct OptionList: View {
    let question: ElicitationSpec.Field
    let choices: [ElicitationSpec.Choice]
    let answers: ElicitationAnswers
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var multi: Bool {
        if case .multi = question.kind { return true }
        return false
    }

    /// Single choice slides one highlight between rows; multi-choice (and Reduce Motion) toggles each row's own.
    private var slideNamespace: Namespace.ID? { multi || reduceMotion ? nil : selection }

    var body: some View {
        VStack(spacing: TrayStyle.rowSpacing) {
            ForEach(choices) { c in
                OptionRow(choice: c, multi: multi, selected: answers.isSelected(question, c),
                          highlightNamespace: slideNamespace, highlightID: "selection-\(question.id)") {
                    withAnimation(Motion.quick) { answers.toggle(question, c) }
                }
            }
        }
    }
}

/// One choice: radio / checkbox symbol (selection never shown by colour alone), title, optional description.
struct OptionRow: View {
    let choice: ElicitationSpec.Choice
    let multi: Bool
    let selected: Bool
    /// When set, the selected background is one shape that moves between the rows sharing this namespace.
    var highlightNamespace: Namespace.ID? = nil
    var highlightID: String = "selection"
    let action: () -> Void
    /// Under the pointer (Mac): the resting fill deepens a little, as a sidebar row does.
    @State private var hovered = false

    private var rowShape: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous) }

    /// The resting fill stays on every row, so the moving highlight never uncovers a gap.
    private var rowFill: some View {
        ZStack {
            rowShape.fill(Theme.textPrimary.opacity(hovered && !selected ? 0.08 : 0.04))
            selectionFill
        }
    }

    @ViewBuilder private var selectionFill: some View {
        if selected {
            if let ns = highlightNamespace {
                rowShape.fill(Theme.accent.opacity(0.12))
                    .matchedGeometryEffect(id: highlightID, in: ns)
            } else {
                rowShape.fill(Theme.accent.opacity(0.12))
                    .transition(.opacity)
            }
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square") : (selected ? "checkmark.circle.fill" : "circle"))
                    .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title).font(.body).foregroundStyle(Theme.textPrimary)
                    #if os(macOS)
                    if let d = choice.detail, !d.isEmpty { Text(d).font(Theme.MacFont.trayDetail).foregroundStyle(Theme.textSecondary) }
                    #else
                    if let d = choice.detail, !d.isEmpty { Text(d).font(.footnote).foregroundStyle(Theme.textSecondary) }
                    #endif
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, TrayStyle.rowHorizontalPadding).padding(.vertical, TrayStyle.rowVerticalPadding)
            .frame(minHeight: TrayStyle.rowMinHeight)
            .background { rowFill }
            .contentShape(rowShape)
        }
        .buttonStyle(.pressable(scale: 0.98))
        #if os(macOS)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        #endif
        .accessibilityAddTraits(selected ? .isSelected : [])
        .haptic(.selection, trigger: selected)
    }
}

/// Every question at once, with the keyboard for "Other" and free-text fields.
struct QuestionSheet: View {
    let spec: ElicitationSpec
    @Bindable var answers: ElicitationAnswers
    let submit: () -> Void
    let skip: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                #if os(macOS)
                // a Mac sheet shows no navigation title, so the sheet names itself
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Agent asks", systemImage: "questionmark.bubble.fill").font(.headline)
                            .labelStyle(SheetTitleLabelStyle())
                        if let msg = spec.message { Text(MarkdownView.inline(msg)).font(.body).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                #else
                if let msg = spec.message { Section { Text(MarkdownView.inline(msg)).font(.body) } }
                #endif
                ForEach(spec.questions) { q in
                    Section {
                        field(q)
                        if let c = spec.custom(for: q) {
                            TextField("Other answer (optional)", text: text(c), prompt: Text("Other answer (optional)"), axis: .vertical)
                                .formFieldLabelHidden()
                        }
                    } header: {
                        Text(q.title)
                    } footer: {
                        if let d = q.detail, spec.questions.count > 1 { Text(d) }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Agent asks")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip", action: skip) }
                ToolbarItem(placement: .confirmationAction) { Button("Submit", action: submit).bold() }
            }
        }
        .sheetDetents([.medium, .large])
    }

    @ViewBuilder private func field(_ f: ElicitationSpec.Field) -> some View {
        switch f.kind {
        case .single(let choices), .multi(let choices):
            let multi: Bool = { if case .multi = f.kind { return true }; return false }()
            ForEach(choices) { c in
                Button { withAnimation(Motion.quick) { answers.toggle(f, c) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: multi ? (answers.isSelected(f, c) ? "checkmark.square.fill" : "square") : (answers.isSelected(f, c) ? "checkmark.circle.fill" : "circle"))
                            .foregroundStyle(answers.isSelected(f, c) ? Theme.accent : Theme.textTertiary)
                            .contentTransition(.symbolEffect(.replace))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.title).foregroundStyle(Theme.textPrimary)
                            if let d = c.detail, !d.isEmpty { Text(d).font(.footnote).foregroundStyle(Theme.textSecondary) }
                        }
                        #if os(macOS)
                        Spacer(minLength: 0)
                        #endif
                    }
                    #if os(macOS)
                    .contentShape(Rectangle())
                    #endif
                }
                #if os(macOS)
                // in a Mac form a bare Button is a bezelled push button; these are rows to pick from
                .buttonStyle(.plain)
                #endif
                .accessibilityAddTraits(answers.isSelected(f, c) ? .isSelected : [])
                .haptic(.selection, trigger: answers.isSelected(f, c))
            }
        case .bool:
            Toggle(f.title, isOn: Binding(get: { answers.values[f.name]?.bool ?? f.defaultValue?.bool ?? false }, set: { answers.values[f.name] = .bool($0) }))
        case .number:
            TextField(f.title, text: Binding(get: { answers.values[f.name]?.double.map { String($0) } ?? "" }, set: { answers.values[f.name] = Double($0).map { .number($0) } ?? .null }))
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
        case .text:
            TextField(f.detail ?? f.title, text: text(f), prompt: Text(f.detail ?? f.title), axis: .vertical)
                .formFieldLabelHidden()
        }
    }

    /// The sheet's title row on the Mac: the symbol in the accent colour, the words in the primary one.
    private struct SheetTitleLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 8) {
                configuration.icon.foregroundStyle(Theme.accent)
                configuration.title
            }
        }
    }

    private func text(_ f: ElicitationSpec.Field) -> Binding<String> {
        Binding(get: { answers.values[f.name]?.string ?? f.defaultValue?.string ?? "" }, set: { answers.values[f.name] = .string($0) })
    }
}
