#if os(iOS)
import SwiftUI

// MARK: - Second Opinion Peer Review Helper

enum IOSSecondOpinion {
    static let maxResponseChars = 6000
    static let maxPromptChars = 2500
    static let maxChangedFiles = 20

    enum ReviewFocus: String, CaseIterable, Identifiable, Sendable {
        case balanced, bugs, architecture
        var id: String { rawValue }

        var title: String {
            switch self { case .balanced: String(localized: "Full Review"); case .bugs: String(localized: "Bugs & Edge Cases"); case .architecture: String(localized: "Design & Simplicity") }
        }
        var subtitle: String {
            switch self {
            case .balanced: String(localized: "Correctness, edge cases & simpler options")
            case .bugs: String(localized: "Logic bugs, races & failure paths")
            case .architecture: String(localized: "Over-engineering & cleaner designs")
            }
        }
        var systemImage: String {
            switch self { case .balanced: "magnifyingglass.circle"; case .bugs: "ladybug"; case .architecture: "square.stack.3d.up" }
        }

        fileprivate var rubric: String {
            switch self {
            case .balanced:
                "Focus on:\n1. Correctness bugs, hidden edge cases, or flawed assumptions.\n2. Subtle regressions, state/concurrency hazards, or unverified claims.\n3. Architectural weaknesses or a strictly simpler alternative."
            case .bugs:
                "Focus aggressively on defects:\n1. Logic bugs, off-by-one/nil/error-path failures, and unhandled edge cases.\n2. Concurrency, lifecycle, caching, or state-synchronization race conditions.\n3. Silent regressions or claims not backed by actual code/tests."
            case .architecture:
                "Focus on design quality and simplicity:\n1. Over-engineering, leaky abstractions, or unnecessary indirection.\n2. Cleaner decomposition, API ergonomics, or native platform idioms.\n3. Concrete simpler alternatives that solve the same problem with less code."
            }
        }
    }

    struct Exchange: Equatable, Sendable {
        let userPrompt, assistantResponse: String
        let changedFiles: [String]
        let promptTruncated, responseTruncated: Bool
    }

    @MainActor static func peerAgents(for store: ChatStore, in model: AppModel) -> [AgentInfo] { model.agents.filter { $0.id != store.agent && model.isReady($0.id) } }
    @MainActor static func canReview(store: ChatStore, model: AppModel) -> Bool { !peerAgents(for: store, in: model).isEmpty && hasAssistantResponse(in: store) }
    @MainActor static func hasAssistantResponse(in store: ChatStore) -> Bool {
        store.entries.reversed().contains { if case .message(let m) = $0, m.role == .agent { return !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }; return false }
    }

    @MainActor static func extractLatestExchange(from store: ChatStore) -> Exchange? {
        let entries = store.entries
        guard let lastAgentIdx = entries.lastIndex(where: {
            if case .message(let m) = $0 { return m.role == .agent && !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return false
        }) else { return nil }

        let turnUserIdx = (0..<lastAgentIdx).reversed().first {
            if case .message(let m) = entries[$0] { return m.role == .user && m.hasVisibleContent }
            return false
        }
        let turnEndIdx = ((lastAgentIdx + 1)..<entries.endIndex).first {
            if case .message(let m) = entries[$0] { return m.role == .user }
            return false
        } ?? entries.endIndex

        let turnSlice = Array(entries[((turnUserIdx ?? -1) + 1)..<turnEndIdx])
        var rawPrompt = ""
        if let uIdx = turnUserIdx, case .message(let userMsg) = entries[uIdx] {
            var parts: [String] = []
            let trimmed = userMsg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
            if !userMsg.files.isEmpty { parts.append("[Attached files: \(userMsg.files.map(\.name).joined(separator: ", "))]") }
            rawPrompt = parts.joined(separator: "\n")
        }

        let rawResponse = turnSlice.compactMap { entry -> String? in
            guard case .message(let m) = entry, m.role == .agent else { return nil }
            let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }.joined(separator: "\n\n")
        guard !rawResponse.isEmpty else { return nil }

        let changedFiles = extractChangedFiles(from: turnSlice, cwd: store.cwd)
        let promptCap = truncateKeepingEnds(rawPrompt, limit: maxPromptChars)
        let responseCap = truncateKeepingEnds(rawResponse, limit: maxResponseChars)
        return Exchange(
            userPrompt: promptCap.text, assistantResponse: responseCap.text, changedFiles: changedFiles,
            promptTruncated: promptCap.truncated, responseTruncated: responseCap.truncated
        )
    }

    @MainActor static func resolveWorkspace(from store: ChatStore, for targetAgentId: String, in model: AppModel) -> (cwd: String, unmountedNote: String?, workspace: SessionWorkspaceRef?) {
        // a conversation in a desktop's folder is reviewed right there, on that desktop
        if let workspace = model.workspace(of: store.sessionId) { return (workspace.root, nil, workspace) }
        let raw = store.cwd?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetHome = model.home(for: targetAgentId)?.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let isContainerCC = targetHome == "/config"
        guard !raw.isEmpty, raw != "~" else { return (targetHome ?? "~", nil, nil) }

        let short = model.shortPath(raw, agent: store.agent)
        if short == "~" { return (targetHome ?? "~", nil, nil) }
        if short.hasPrefix("~/") {
            let rel = String(short.dropFirst(2))
            if isContainerCC {
                let mounted = rel == "workspace" || rel.hasPrefix("workspace/") || rel == "Downloads" || rel.hasPrefix("Downloads/")
                return mounted ? ("/config/\(rel)", nil, nil) : ("/config", short, nil)
            }
            if let targetHome, !targetHome.isEmpty { return ("\(targetHome)/\(rel)", nil, nil) }
            return (short, nil, nil)
        }
        return isContainerCC ? ("/config", short, nil) : (raw, nil, nil)
    }

    static func buildReviewPrompt(
        exchange: Exchange, fromAgentLabel: String, focus: ReviewFocus = .balanced,
        customNote: String = "", unmountedWorkspaceNote: String? = nil
    ) -> String {
        var sections: [String] = [
            "You are providing an independent second-opinion review of another coding agent's (\(fromAgentLabel)) latest response.\nAct as a sharp, constructive, adversarial senior engineer. Be direct and concrete; skip praise and restatement of things that are already fine. Do NOT edit files unless explicitly asked.",
            focus.rubric
        ]
        if let unmounted = unmountedWorkspaceNote, !unmounted.isEmpty {
            sections.append("Workspace note: The original folder (\(unmounted)) is outside your mounted paths, so base your review on the excerpt below without assuming local file access.")
        } else if !exchange.changedFiles.isEmpty {
            sections.append("Workspace note: Inspect the actual files and `git diff` in this workspace rather than trusting the summary alone.")
        }
        sections.append("Format:\n- Start with a 1-line Verdict: **Ship**, **Ship with minor fixes**, or **Revisit**.\n- List findings ordered by severity (**High** / **Medium** / **Low**) with exact file/symbol references and concrete fixes.\n- If there are no real issues, say so briefly.")

        let note = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { sections.append("### Reviewer Focus Note\n\(note)") }
        if !exchange.userPrompt.isEmpty {
            sections.append("### User Prompt\(exchange.promptTruncated ? " (trimmed)" : "")\n\(exchange.userPrompt)")
        }
        if !exchange.changedFiles.isEmpty {
            let shown = exchange.changedFiles.prefix(maxChangedFiles).map { "- `\($0)`" }
            let extra = exchange.changedFiles.count - shown.count
            sections.append("### Files Changed in Last Turn\n" + shown.joined(separator: "\n") + (extra > 0 ? "\n- (+\(extra) more)" : ""))
        }
        sections.append("### \(fromAgentLabel)'s Response\(exchange.responseTruncated ? " (trimmed)" : "")\n\(exchange.assistantResponse)")
        return sections.joined(separator: "\n\n")
    }

    private static func extractChangedFiles(from steps: [ChatEntry], cwd: String?) -> [String] {
        var seen = Set<String>(); var files: [String] = []
        let basePrefix: String? = cwd.flatMap { $0.isEmpty ? nil : ($0.hasSuffix("/") ? $0 : $0 + "/") }
        for tool in TurnChanges.tools(steps)
        where ["edit", "delete", "move"].contains(tool.kind) && !["failed", "pending", "in_progress"].contains(tool.status) {
            guard let rawPath = tool.editedPath, !rawPath.isEmpty else { continue }
            let display = (basePrefix != nil && rawPath.hasPrefix(basePrefix!)) ? String(rawPath.dropFirst(basePrefix!.count)) : rawPath
            if seen.insert(display).inserted { files.append(display) }
        }
        return files
    }

    private static func truncateKeepingEnds(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let marker = "\n\n[… truncated \(text.count - limit) characters …]\n\n"
        let budget = max(0, limit - marker.count)
        let headCount = Int(Double(budget) * 0.62)
        let head = String(text.prefix(headCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(text.suffix(budget - headCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (head + marker + tail, true)
    }
}

// MARK: - iOS Second Opinion Sheet

struct IOSSecondOpinionSheet: View {
    let store: ChatStore
    let onOpenSession: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAgentId = ""
    @State private var focus: IOSSecondOpinion.ReviewFocus = .balanced
    @State private var customNote = ""
    @State private var launching = false
    @State private var errorMessage: String?
    @State private var cachedExchange: IOSSecondOpinion.Exchange?
    @State private var launchTask: Task<Void, Never>?

    private var peers: [AgentInfo] { IOSSecondOpinion.peerAgents(for: store, in: model) }
    private var activeAgent: AgentInfo? { peers.first { $0.id == selectedAgentId } ?? peers.first }
    private var activeTint: Color { Theme.agentTint(for: activeAgent?.id ?? "agy") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if peers.isEmpty {
                        banner("No other ready agent available right now.", icon: "bolt.horizontal.circle", tint: Theme.attention)
                    } else {
                        peerPickerSection
                        focusPickerSection
                        customNoteSection
                        if let cachedExchange { exchangePreviewCard(cachedExchange) }
                        if let errorMessage {
                            banner(errorMessage, icon: "exclamationmark.triangle.fill", tint: Theme.danger).transition(Motion.reveal)
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { if let peer = activeAgent { launchBar(for: peer) } }
            .background {
                ZStack {
                    SpaceBackground(stars: false)
                    RadialGradient(colors: [activeTint.opacity(0.11), .clear], center: .top, startRadius: 10, endRadius: 340)
                        .ignoresSafeArea().animation(Motion.quick, value: activeAgent?.id)
                }
            }
            .navigationTitle("Second Opinion")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if selectedAgentId.isEmpty { selectedAgentId = peers.first?.id ?? "" }
            if cachedExchange == nil { cachedExchange = IOSSecondOpinion.extractLatestExchange(from: store) }
        }
        .onDisappear { launchTask?.cancel(); launchTask = nil }
    }

    private var peerPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reviewer").sectionLabelStyle()
            VStack(spacing: 8) {
                ForEach(peers) { peer in
                    let isSelected = activeAgent?.id == peer.id
                    let tint = Theme.agentTint(for: peer.id)
                    let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    Button {
                        Haptics.selection()
                        withAnimation(.spring(duration: 0.26, bounce: 0.28)) { selectedAgentId = peer.id }
                    } label: {
                        HStack(spacing: 10) {
                            AgentIcon(agent: peer.id, size: 18)
                            Text(verbatim: peer.label).font(.subheadline.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary).lineLimit(1)
                            Spacer(minLength: 6)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .semibold)).foregroundStyle(isSelected ? tint : Theme.textTertiary.opacity(0.45))
                        }
                        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 46)
                        .background(isSelected ? tint.opacity(0.16) : Theme.bgRaised, in: shape)
                        .overlay { shape.strokeBorder(isSelected ? tint.opacity(0.62) : Theme.hairline, lineWidth: isSelected ? 1.5 : 1) }
                        .contentShape(shape)
                    }.buttonStyle(.pressable(scale: 0.985))
                }
            }
        }
    }

    private var focusPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Review Focus").sectionLabelStyle()
            VStack(spacing: 6) {
                ForEach(IOSSecondOpinion.ReviewFocus.allCases) { option in
                    let isSelected = focus == option
                    let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    Button { Haptics.selection(); withAnimation(Motion.quick) { focus = option } } label: {
                        HStack(spacing: 10) {
                            Image(systemName: option.systemImage).font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isSelected ? activeTint : Theme.textSecondary).frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: option.title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                                Text(verbatim: option.subtitle).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            if isSelected { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(activeTint) }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(isSelected ? activeTint.opacity(0.12) : Theme.bgRaised, in: shape)
                        .overlay { shape.strokeBorder(isSelected ? activeTint.opacity(0.48) : Theme.hairline, lineWidth: 1) }
                        .contentShape(shape)
                    }.buttonStyle(.pressable(scale: 0.98))
                }
            }
        }
    }

    private var customNoteSection: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Focus Note (Optional)").sectionLabelStyle()
            TextField("e.g. verify concurrency or edge cases…", text: $customNote, axis: .vertical)
                .font(.subheadline).lineLimit(1...3).padding(.horizontal, 12).padding(.vertical, 10)
                .background(Theme.bgSunken, in: shape).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
        }
    }

    private func exchangePreviewCard(_ ex: IOSSecondOpinion.Exchange) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let snippet = ex.userPrompt.isEmpty ? ex.assistantResponse : ex.userPrompt
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                AgentIcon(agent: store.agent, size: 14)
                Text("Reviewing \(model.agentLabel(store.agent))'s latest turn").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 6)
                if !ex.changedFiles.isEmpty {
                    let count = ex.changedFiles.count
                    Label(count == 1 ? "1 file" : "\(count) files", systemImage: "doc.badge.plus")
                        .font(.caption2.weight(.semibold)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Theme.accent.opacity(0.12), in: Capsule())
                }
            }
            Text(verbatim: snippet.replacingOccurrences(of: "\n", with: " ")).font(.caption).foregroundStyle(Theme.textTertiary).lineLimit(2)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgSunken.opacity(0.88), in: shape).overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1) }
    }

    private func launchBar(for peer: AgentInfo) -> some View {
        let disabled = launching || cachedExchange == nil
        let tint = Theme.agentTint(for: peer.id)
        return VStack(spacing: 0) {
            Divider().overlay(Theme.hairline)
            Button { launchReview(for: peer) } label: {
                HStack(spacing: 8) {
                    if launching { ActivitySpinner(size: 16, color: .white) }
                    else { Image(systemName: "arrow.triangle.branch").font(.subheadline.weight(.semibold)) }
                    Text(String(localized: "Ask \(peer.label) to Review")).font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.glassProminent)
            .tint(tint)
            .disabled(disabled)
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 14)
        }.background(.ultraThinMaterial)
    }

    private func banner(_ text: String, icon: String, tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        return HStack(spacing: 10) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            Text(verbatim: text).font(.footnote).foregroundStyle(Theme.textPrimary)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: shape).overlay { shape.strokeBorder(tint.opacity(0.32), lineWidth: 1) }
    }

    private func launchReview(for peer: AgentInfo) {
        guard !launching, let exchange = cachedExchange ?? IOSSecondOpinion.extractLatestExchange(from: store) else { return }
        launching = true; errorMessage = nil
        let resolved = IOSSecondOpinion.resolveWorkspace(from: store, for: peer.id, in: model)
        let prompt = IOSSecondOpinion.buildReviewPrompt(
            exchange: exchange, fromAgentLabel: model.agentLabel(store.agent),
            focus: focus, customNote: customNote, unmountedWorkspaceNote: resolved.unmountedNote
        )
        launchTask?.cancel()
        launchTask = Task { @MainActor in
            do {
                let newId = try await model.newSession(cwd: resolved.cwd, agent: peer.id, workspace: resolved.workspace)
                let reviewStore = model.store(for: newId)
                guard !Task.isCancelled else { model.detach(reviewStore); return }
                if !reviewStore.attached { await model.attach(reviewStore) }
                guard !Task.isCancelled else { model.detach(reviewStore); return }
                model.send(reviewStore, text: prompt, images: [])
                Haptics.impact(.medium)
                launching = false; dismiss(); onOpenSession(newId)
            } catch {
                guard !Task.isCancelled else { return }
                launching = false; errorMessage = error.localizedDescription; Haptics.error()
            }
        }
    }
}

#endif
