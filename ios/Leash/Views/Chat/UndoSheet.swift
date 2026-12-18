import SwiftUI

/// Identifies a user message bubble targeted by "Undo to this point".
struct UndoTarget: Identifiable {
    let id = UUID()
    let seq: Int?
    let messageId: String?
    let userIndex: Int?
    let previewText: String

    init(item: MessageItem, userIndex: Int?) {
        self.seq = item.firstSeq
        self.messageId = item.messageId
        self.userIndex = userIndex
        self.previewText = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Confirmation sheet for "Undo to this point": previews the conversation rollback mode (native rewind vs. per-turn
/// branch) and lets the user choose between conversation-only rollback or also reverting modified workspace files.
struct UndoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let target: UndoTarget
    let onCompleted: (UndoResult) -> Void

    @State private var preview: UndoPreview?
    @State private var loading = true
    @State private var executing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    promptQuote
                    if loading {
                        HStack(spacing: 10) {
                            ActivitySpinner(size: 16)
                            Text("Checking workspace changes…")
                                .font(.callout)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    } else if let preview, preview.supported {
                        modeSummary(preview)
                        filesSection(preview)
                    } else if let preview {
                        unsupportedBanner(preview.reason)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(Theme.danger)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
                    }

                    if let preview, preview.supported {
                        actionButtons(preview)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Undo to this point")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(executing)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 280, idealHeight: 380)
        #else
        .sheetDetents([.medium, .large])
        #endif
        .task { await loadPreview() }
    }

    @ViewBuilder private var promptQuote: some View {
        let excerpt = (preview?.promptText.isEmpty == false ? preview!.promptText : target.previewText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !excerpt.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Message to restore to composer")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.textTertiary)
                Text(excerpt)
                    .font(.callout)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
            }
        }
    }

    @ViewBuilder private func modeSummary(_ p: UndoPreview) -> some View {
        let icon = p.mode == "rewind" ? "arrow.uturn.backward.circle.fill" : "arrow.triangle.branch"
        let title: String = {
            switch p.mode {
            case "rewind": return String(localized: "Rewind conversation in place")
            case "new_session": return String(localized: "Start a fresh conversation")
            default: return String(localized: "Branch into a new conversation")
            }
        }()
        let detail: String = {
            switch p.mode {
            case "rewind":
                return String(localized: "Removes this message and \(max(0, p.turnsRemoved - 1)) following turn(s) from the conversation, and places the prompt back in your composer.")
            case "new_session":
                return String(localized: "Starts a fresh session with the same workspace and settings, keeping the original conversation intact, and places the prompt in your composer.")
            default:
                return String(localized: "Creates a new branched conversation before this message, keeping the original conversation intact, and places the prompt back in your composer.")
            }
        }()
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.footnote).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
    }

    @ViewBuilder private func filesSection(_ p: UndoPreview) -> some View {
        if p.canRevertFiles && p.changedFileCount > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.clock")
                        .foregroundStyle(Theme.attention)
                    Text("\(p.changedFileCount) workspace file(s) changed since this point")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(p.changedFiles.prefix(8), id: \.self) { file in
                        Text(file)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if p.changedFileCount > 8 {
                        Text("…and \(p.changedFileCount - 8) more")
                            .font(.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))

                if p.headChanged {
                    Label("Git HEAD changed after this point. Reverting files restores the working tree without rewriting Git commits.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(Theme.attention)
                }
            }
        } else if p.canRevertFiles {
            Label("No workspace file changes since this point.", systemImage: "checkmark.circle")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        } else {
            let reasonText: String = {
                switch p.fileRevertUnavailableReason {
                case "not_git": return String(localized: "Workspace is not a Git repository — only conversation history can be undone.")
                case "missing_tree": return String(localized: "File snapshot is no longer available — only conversation history can be undone.")
                default: return String(localized: "No file snapshot recorded for this turn — only conversation history can be undone.")
                }
            }()
            Label(reasonText, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    @ViewBuilder private func unsupportedBanner(_ reason: String?) -> some View {
        let text: String = {
            switch reason {
            case "busy": return String(localized: "Wait for the current turn to finish before undoing.")
            case "message_not_found": return String(localized: "Could not locate this message in the bridge's session history.")
            default: return String(localized: "This agent does not support undoing to this message.")
            }
        }()
        Label(text, systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder private func actionButtons(_ p: UndoPreview) -> some View {
        VStack(spacing: 10) {
            if p.canRevertFiles && p.changedFileCount > 0 {
                Button(role: .destructive) {
                    runUndo(revertFiles: true)
                } label: {
                    HStack(spacing: 8) {
                        if executing { ActivitySpinner(size: 14) }
                        Text("Undo conversation & revert \(p.changedFileCount) file(s)")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.danger)
                .disabled(executing)

                Button {
                    runUndo(revertFiles: false)
                } label: {
                    Text("Undo conversation only")
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(executing)
            } else {
                Button {
                    runUndo(revertFiles: false)
                } label: {
                    HStack(spacing: 8) {
                        if executing { ActivitySpinner(size: 14) }
                        Text(p.canRevertFiles ? String(localized: "Undo to this point") : String(localized: "Undo conversation only"))
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(executing)
            }
        }
        .padding(.top, 4)
    }

    private func loadPreview() async {
        loading = true
        errorMessage = nil
        do {
            preview = try await model.undoPreview(store, seq: target.seq, messageId: target.messageId, userIndex: target.userIndex)
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func runUndo(revertFiles: Bool) {
        guard !executing else { return }
        executing = true
        errorMessage = nil
        Task {
            do {
                let res = try await model.performUndo(
                    store,
                    seq: target.seq,
                    messageId: target.messageId,
                    userIndex: target.userIndex,
                    revertFiles: revertFiles
                )
                Haptics.success()
                dismiss()
                onCompleted(res)
            } catch {
                errorMessage = error.localizedDescription
                executing = false
                Haptics.error()
            }
        }
    }
}
