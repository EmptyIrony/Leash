import SwiftUI

// MARK: - Second Opinion (Peer Agent Red-Team Review in Split View)

/// Launches an independent peer agent in LeashMac's native Split View to review the latest turn side-by-side.
enum MacSecondOpinion {
    static let maxResponseChars = 6000
    static let maxPromptChars = 2500
    static let maxChangedFiles = 20

    enum ReviewFocus: String, CaseIterable, Identifiable, Sendable {
        case balanced
        case bugs
        case architecture

        var id: String { rawValue }

        var title: String {
            switch self {
            case .balanced: return String(localized: "Full Review")
            case .bugs: return String(localized: "Bugs & Edge Cases")
            case .architecture: return String(localized: "Design & Simplicity")
            }
        }

        var subtitle: String {
            switch self {
            case .balanced: return String(localized: "Correctness, edge cases & simpler options")
            case .bugs: return String(localized: "Logic bugs, races & failure paths")
            case .architecture: return String(localized: "Over-engineering & cleaner designs")
            }
        }

        var systemImage: String {
            switch self {
            case .balanced: return "magnifyingglass.circle"
            case .bugs: return "ladybug"
            case .architecture: return "square.stack.3d.up"
            }
        }

        fileprivate var rubric: String {
            switch self {
            case .balanced:
                return """
                Focus on:
                1. Correctness bugs, hidden edge cases, or flawed assumptions.
                2. Subtle regressions, state/concurrency hazards, or unverified claims.
                3. Architectural weaknesses or a strictly simpler alternative.
                """
            case .bugs:
                return """
                Focus aggressively on defects:
                1. Logic bugs, off-by-one/nil/error-path failures, and unhandled edge cases.
                2. Concurrency, lifecycle, caching, or state-synchronization race conditions.
                3. Silent regressions or claims not backed by actual code/tests.
                """
            case .architecture:
                return """
                Focus on design quality and simplicity:
                1. Over-engineering, leaky abstractions, or unnecessary indirection.
                2. Cleaner decomposition, API ergonomics, or native platform idioms.
                3. Concrete simpler alternatives that solve the same problem with less code.
                """
            }
        }
    }

    struct Exchange: Equatable, Sendable {
        let userPrompt: String
        let assistantResponse: String
        let changedFiles: [String]
        let promptTruncated: Bool
        let responseTruncated: Bool
    }

    @MainActor private static var activeLaunches: Set<String> = []

    /// Other ready agents available to peer-review this conversation.
    @MainActor
    static func peerAgents(for store: ChatStore, in model: AppModel) -> [AgentInfo] {
        model.agents.filter { $0.id != store.agent && $0.isReady }
    }

    /// True when the conversation has at least one assistant text response and another ready agent exists.
    @MainActor
    static func canReview(store: ChatStore, model: AppModel) -> Bool {
        !peerAgents(for: store, in: model).isEmpty && hasAssistantResponse(in: store)
    }

    /// Lightweight O(1)-typical check for SwiftUI menu rendering without allocating prompt text.
    @MainActor
    static func hasAssistantResponse(in store: ChatStore) -> Bool {
        store.entries.reversed().contains { entry in
            if case .message(let msg) = entry, msg.role == .agent {
                return !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }
    }

    /// Extracts the latest completed/visible user-assistant exchange and any files edited in that turn.
    @MainActor
    static func extractLatestExchange(from store: ChatStore) -> Exchange? {
        let entries = store.entries
        guard let lastAgentIdx = entries.lastIndex(where: {
            if case .message(let m) = $0 {
                return m.role == .agent && !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }) else {
            return nil
        }

        var turnUserIdx: Int?
        if lastAgentIdx > 0 {
            for i in stride(from: lastAgentIdx - 1, through: 0, by: -1) {
                if case .message(let m) = entries[i], m.role == .user, m.hasVisibleContent {
                    turnUserIdx = i
                    break
                }
            }
        }

        // Stop before any subsequent user turn (e.g. a newer turn still running without assistant text yet).
        var turnEndIdx = entries.endIndex
        if lastAgentIdx + 1 < entries.endIndex {
            for i in (lastAgentIdx + 1)..<entries.endIndex {
                if case .message(let m) = entries[i], m.role == .user {
                    turnEndIdx = i
                    break
                }
            }
        }

        let turnSlice = Array(entries[((turnUserIdx ?? -1) + 1)..<turnEndIdx])

        var rawPrompt = ""
        if let uIdx = turnUserIdx, case .message(let userMsg) = entries[uIdx] {
            var parts: [String] = []
            let trimmed = userMsg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
            if !userMsg.files.isEmpty {
                parts.append("[Attached files: \(userMsg.files.map(\.name).joined(separator: ", "))]")
            }
            rawPrompt = parts.joined(separator: "\n")
        }

        let agentTexts: [String] = turnSlice.compactMap { entry in
            guard case .message(let m) = entry, m.role == .agent else { return nil }
            let trimmed = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let rawResponse = agentTexts.joined(separator: "\n\n")
        guard !rawResponse.isEmpty else { return nil }

        let changedFiles = extractChangedFiles(from: turnSlice, cwd: store.cwd)
        let promptCap = truncateKeepingEnds(rawPrompt, limit: maxPromptChars)
        let responseCap = truncateKeepingEnds(rawResponse, limit: maxResponseChars)

        return Exchange(
            userPrompt: promptCap.text,
            assistantResponse: responseCap.text,
            changedFiles: changedFiles,
            promptTruncated: promptCap.truncated,
            responseTruncated: responseCap.truncated
        )
    }

    /// Builds a concise, adversarial senior-engineer review prompt for the peer agent.
    static func buildReviewPrompt(
        exchange: Exchange,
        fromAgentLabel: String,
        focus: ReviewFocus = .balanced,
        customNote: String = "",
        unmountedWorkspaceNote: String? = nil
    ) -> String {
        var sections: [String] = [
            """
            You are providing an independent second-opinion review of another coding agent's (\(fromAgentLabel)) latest response.
            Act as a sharp, constructive, adversarial senior engineer. Be direct and concrete; skip praise and restatement of things that are already fine. Do NOT edit files unless explicitly asked.
            """,
            focus.rubric
        ]

        if let unmounted = unmountedWorkspaceNote, !unmounted.isEmpty {
            sections.append("Workspace note: The original folder (\(unmounted)) is outside your mounted paths, so base your review on the excerpt below without assuming local file access.")
        } else if !exchange.changedFiles.isEmpty {
            sections.append("Workspace note: Inspect the actual files and `git diff` in this workspace rather than trusting the summary alone.")
        }

        sections.append("""
        Format:
        - Start with a 1-line Verdict: **Ship**, **Ship with minor fixes**, or **Revisit**.
        - List findings ordered by severity (**High** / **Medium** / **Low**) with exact file/symbol references and concrete fixes.
        - If there are no real issues, say so briefly.
        """)

        let note = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { sections.append("### Reviewer Focus Note\n\(note)") }

        if !exchange.userPrompt.isEmpty {
            let suffix = exchange.promptTruncated ? " (trimmed)" : ""
            sections.append("### User Prompt\(suffix)\n\(exchange.userPrompt)")
        }

        if !exchange.changedFiles.isEmpty {
            let shown = exchange.changedFiles.prefix(maxChangedFiles).map { "- `\($0)`" }
            let extra = exchange.changedFiles.count - shown.count
            var fileBlock = "### Files Changed in Last Turn\n" + shown.joined(separator: "\n")
            if extra > 0 { fileBlock += "\n- (+\(extra) more)" }
            sections.append(fileBlock)
        }

        let respSuffix = exchange.responseTruncated ? " (trimmed)" : ""
        sections.append("### \(fromAgentLabel)'s Response\(respSuffix)\n\(exchange.assistantResponse)")
        return sections.joined(separator: "\n\n")
    }

    /// Maps the source conversation's cwd cleanly across native Mac agents and containerized Claude Code.
    @MainActor
    static func resolveWorkspace(from store: ChatStore, for targetAgentId: String, in model: AppModel) -> (cwd: String, unmountedNote: String?, workspace: SessionWorkspaceRef?) {
        // a conversation in a desktop's folder is reviewed right there, on that desktop
        if let workspace = model.workspace(of: store.sessionId) { return (workspace.root, nil, workspace) }
        let raw = store.cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourcePath = (raw?.isEmpty == false) ? raw! : "~"
        let canonical = MacWorkspaceMapper.canonicalize(sourcePath, agent: store.agent, model: model)
        switch MacWorkspaceMapper.resolve(canonical.canonicalPath, for: targetAgentId, in: model) {
        case .mapped(let agentPath, _):
            return (agentPath, nil, nil)
        case .unmountedInCC(let macDisplay):
            return (model.home(for: targetAgentId) ?? "/config", macDisplay, nil)
        }
    }

    /// Creates a peer review session in the mapped workspace, opens Split View, and dispatches the review prompt.
    @MainActor
    static func launch(
        from store: ChatStore,
        toAgent targetAgentId: String,
        focus: ReviewFocus = .balanced,
        customNote: String = "",
        model: AppModel,
        navigation: MacNavigation
    ) async {
        let targetLabel = model.agentLabel(targetAgentId)
        guard let exchange = extractLatestExchange(from: store) else {
            MacToastCenter.shared.show(String(localized: "No assistant response to review yet"), systemImage: "exclamationmark.circle", tint: Theme.attention)
            return
        }
        guard model.isReady(targetAgentId) else {
            MacToastCenter.shared.show(String(localized: "\(targetLabel) is not ready right now"), systemImage: "exclamationmark.triangle.fill", tint: Theme.attention)
            return
        }

        let launchKey = "\(store.sessionId)->\(targetAgentId)"
        guard activeLaunches.insert(launchKey).inserted else { return }
        defer { activeLaunches.remove(launchKey) }

        let resolved = resolveWorkspace(from: store, for: targetAgentId, in: model)
        let prompt = buildReviewPrompt(
            exchange: exchange,
            fromAgentLabel: model.agentLabel(store.agent),
            focus: focus,
            customNote: customNote,
            unmountedWorkspaceNote: resolved.unmountedNote
        )

        do {
            let newId = try await model.newSession(cwd: resolved.cwd, agent: targetAgentId, workspace: resolved.workspace)
            let reviewStore = model.store(for: newId)
            if navigation.showInspector && navigation.inspectorTab == .split && navigation.splitSessionId == store.sessionId {
                navigation.select(newId)
            } else {
                navigation.openSplitView(sessionId: newId)
            }
            model.send(reviewStore, text: prompt, images: [])
            MacToastCenter.shared.show(
                String(localized: "Review started with \(targetLabel) in Split View"),
                systemImage: "arrow.triangle.branch",
                tint: AgentAura.color(for: targetAgentId)
            )
        } catch {
            MacToastCenter.shared.show(
                String(localized: "Couldn't start review: \(error.localizedDescription)"),
                systemImage: "exclamationmark.triangle.fill",
                tint: Theme.danger
            )
        }
    }

    // MARK: - Private Helpers

    private static func extractChangedFiles(from steps: [ChatEntry], cwd: String?) -> [String] {
        var seen = Set<String>()
        var files: [String] = []
        let basePrefix: String? = cwd.flatMap { $0.isEmpty ? nil : ($0.hasSuffix("/") ? $0 : $0 + "/") }

        for tool in TurnChanges.tools(steps)
        where ["edit", "delete", "move"].contains(tool.kind) && !["failed", "pending", "in_progress"].contains(tool.status) {
            guard let rawPath = tool.editedPath, !rawPath.isEmpty else { continue }
            let display = (basePrefix != nil && rawPath.hasPrefix(basePrefix!)) ? String(rawPath.dropFirst(basePrefix!.count)) : rawPath
            if seen.insert(display).inserted { files.append(display) }
        }
        return files
    }

    /// Preserves both opening context and final conclusions when capping long transcripts.
    private static func truncateKeepingEnds(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let omitted = text.count - limit
        let marker = "\n\n[… truncated \(omitted) characters …]\n\n"
        let budget = max(0, limit - marker.count)
        let headCount = Int(Double(budget) * 0.62)
        let head = String(text.prefix(headCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(text.suffix(budget - headCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (head + marker + tail, true)
    }
}

// MARK: - Composer "+" Submenu (Zero-Clutter 1-Click Entry)

/// Drop-in submenu for the composer `+` menu: 1-click Second Opinion launch per peer agent,
/// quick focus variants, and an optional custom-note popover trigger.
struct MacSecondOpinionMenu: View {
    let store: ChatStore
    var embedded: Bool = false
    var onCustomize: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation: MacNavigation?

    var body: some View {
        let peers = MacSecondOpinion.peerAgents(for: store, in: model)
        if !embedded, let navigation, !peers.isEmpty, MacSecondOpinion.hasAssistantResponse(in: store) {
            Divider()
            Menu {
                ForEach(peers) { peer in
                    Button { start(peer.id, focus: .balanced, navigation: navigation) } label: {
                        Label(String(localized: "Ask \(peer.label)"), systemImage: "sparkles")
                    }
                }
                Divider()
                if peers.count == 1, let peer = peers.first {
                    ForEach([MacSecondOpinion.ReviewFocus.bugs, .architecture]) { focus in
                        Button { start(peer.id, focus: focus, navigation: navigation) } label: {
                            Label("\(peer.label): \(focus.title)", systemImage: focus.systemImage)
                        }
                    }
                } else {
                    Menu {
                        ForEach([MacSecondOpinion.ReviewFocus.bugs, .architecture]) { focus in
                            Menu {
                                ForEach(peers) { peer in
                                    Button(peer.label) { start(peer.id, focus: focus, navigation: navigation) }
                                }
                            } label: {
                                Label(focus.title, systemImage: focus.systemImage)
                            }
                        }
                    } label: {
                        Label("Focused Review", systemImage: "scope")
                    }
                }
                if let onCustomize {
                    Divider()
                    Button { onCustomize() } label: {
                        Label("Custom Review…", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                Label("Second Opinion", systemImage: "arrow.triangle.branch")
            }
        }
    }

    private func start(_ agentId: String, focus: MacSecondOpinion.ReviewFocus, navigation: MacNavigation) {
        Task {
            await MacSecondOpinion.launch(from: store, toAgent: agentId, focus: focus, model: model, navigation: navigation)
        }
    }
}

// MARK: - Optional Compact Custom Review Popover

/// Compact popover for choosing peer agent, review focus, and an optional custom instruction before Split View launch.
struct MacSecondOpinionPopover: View {
    let store: ChatStore
    var initialAgentId: String? = nil
    var onDismiss: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation: MacNavigation?

    @State private var selectedAgentId = ""
    @State private var focus: MacSecondOpinion.ReviewFocus = .balanced
    @State private var customNote = ""
    @State private var launching = false

    private var peers: [AgentInfo] { MacSecondOpinion.peerAgents(for: store, in: model) }

    private var activeAgentId: String {
        if peers.contains(where: { $0.id == selectedAgentId }) { return selectedAgentId }
        if let initialAgentId, peers.contains(where: { $0.id == initialAgentId }) { return initialAgentId }
        return peers.first?.id ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.accent)
                Text("Second Opinion").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("Opens in Split View").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.textTertiary)
            }

            if peers.isEmpty {
                Text("No other ready agent available right now.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                HStack(spacing: 6) {
                    ForEach(peers) { peer in
                        let isSelected = activeAgentId == peer.id
                        let tint = AgentAura.color(for: peer.id)
                        Button { withAnimation(Motion.quick) { selectedAgentId = peer.id } } label: {
                            HStack(spacing: 5) {
                                AgentIcon(agent: peer.id, size: 13)
                                Text(verbatim: peer.label).font(.system(size: 12, weight: isSelected ? .semibold : .medium)).lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                            .padding(.horizontal, 9).frame(maxWidth: .infinity).frame(height: 28)
                            .background(isSelected ? tint.opacity(0.16) : Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(isSelected ? tint.opacity(0.5) : Theme.macHairline, lineWidth: 1) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable(scale: 0.98))
                    }
                }

                VStack(spacing: 4) {
                    ForEach(MacSecondOpinion.ReviewFocus.allCases) { option in
                        let isSelected = focus == option
                        Button { withAnimation(Motion.quick) { focus = option } } label: {
                            HStack(spacing: 8) {
                                Image(systemName: option.systemImage).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isSelected ? Theme.accent : Theme.textSecondary).frame(width: 16)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                                    Text(option.subtitle).font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if isSelected { Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.accent) }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(isSelected ? Theme.accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressable(scale: 0.98))
                    }
                }

                TextField("Optional note (e.g. check races)…", text: $customNote)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit { triggerLaunch() }

                HStack {
                    Spacer()
                    let ctaTint = AgentAura.color(for: activeAgentId)
                    let disabled = launching || activeAgentId.isEmpty || navigation == nil
                    Button { triggerLaunch() } label: {
                        HStack(spacing: 6) {
                            if launching { ProgressView().controlSize(.mini).tint(.white) }
                            else { Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .semibold)) }
                            Text(String(localized: "Review with \(model.agentLabel(activeAgentId))")).font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 30)
                        .background(ctaTint.opacity(disabled ? 0.42 : 1.0), in: Capsule()).contentShape(Capsule())
                    }
                    .buttonStyle(.pressable).disabled(disabled)
                }
            }
        }
        .padding(14).frame(width: 348)
        .onAppear { if selectedAgentId.isEmpty { selectedAgentId = initialAgentId ?? peers.first?.id ?? "" } }
    }

    private func triggerLaunch() {
        guard !launching, let navigation, !activeAgentId.isEmpty else { return }
        launching = true
        let targetId = activeAgentId, chosenFocus = focus, note = customNote
        Task {
            await MacSecondOpinion.launch(from: store, toAgent: targetId, focus: chosenFocus, customNote: note, model: model, navigation: navigation)
            launching = false
            onDismiss()
        }
    }
}
