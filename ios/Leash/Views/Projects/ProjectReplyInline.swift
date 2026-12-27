import SwiftUI

/// One line back to a task from its card: a decision, or how to go on. Pictures and files are the page's.
struct ProjectReplyInline: View {
    let project: Project
    let task: ProjectTask
    /// Opened by a tap on Reply: the keyboard comes with it.
    var takesFocus = false
    var sent: () -> Void = {}

    @FocusState private var focused: Bool
    private var projects: ProjectsModel { .shared }

    private var draft: Binding<String> {
        Binding(get: { projects.replyDrafts[task.id] ?? "" }, set: { projects.replyDrafts[task.id] = $0 })
    }

    private var canReply: Bool { ProjectTaskCommands(project: project, task: task).canReply }
    private var busy: Bool { projects.busy.contains(task.replyKey) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("Reply", text: draft, prompt: Text(task.replyPrompt), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .font(ProjectTaskFont.text)
                .focused($focused)
                #if os(macOS)
                .onSubmit(send)
                #endif
                .padding(.leading, 12)
                .padding(.vertical, 6)
                .frame(minHeight: ProjectTaskMetrics.target)
            ProjectSendButton(enabled: canReply && !busy && ComposerLogic.hasText(draft.wrappedValue), busy: busy, action: send)
        }
        .background(Theme.bgSunken, in: shape)
        .overlay { shape.strokeBorder(focused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
        .contentShape(shape)
        // the card behind it opens the task on a tap
        .onTapGesture { focused = true }
        .disabled(!canReply)
        .opacity(canReply ? 1 : 0.5)
        .onAppear { if takesFocus { focused = true } }
        .animation(Motion.quick, value: focused)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: ProjectTaskMetrics.target / 2, style: .continuous) }

    private func send() {
        let text = draft.wrappedValue.trimmed
        guard canReply, !busy, !text.isEmpty else { return }
        let projects = projects, id = task.id, project = project.id
        Task {
            guard await projects.perform(task.replyKey, { try await projects.reply(text, to: id, in: project) }) else { return }
            if (projects.replyDrafts[id] ?? "").trimmed == text { projects.replyDrafts[id] = nil }
            focused = false
            sent()
        }
    }
}

/// The arrow in a circle.
struct ProjectSendButton: View {
    let enabled: Bool
    var busy = false
    let action: () -> Void

    #if os(macOS)
    private static let size: CGFloat = 24
    #else
    private static let size: CGFloat = 34
    #endif

    var body: some View {
        Button(action: action) {
            ZStack {
                if busy {
                    ActivitySpinner(size: 14, color: .white)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: Self.size * 0.48, weight: .bold))
                        .foregroundStyle(enabled ? Color.white : Theme.textTertiary)
                }
            }
            .frame(width: Self.size, height: Self.size)
            .background(enabled || busy ? Theme.accent : Theme.hairline, in: .circle)
            .frame(width: ProjectTaskMetrics.target, height: ProjectTaskMetrics.target)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled || busy)
        .animation(Motion.quick, value: enabled)
        .accessibilityLabel("Send")
    }
}
