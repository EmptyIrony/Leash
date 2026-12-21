import SwiftUI

/// Obsidian Liquid Glass floating status pill & hover card rendered inside `MacAmbientPillController`'s panel.
struct MacAmbientPillView: View {
    let controller: MacAmbientPillController
    let model: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var telemetryTick = 0
    @State private var attentionPulse = false

    private static let obsidianBase = Color(red: 0.039, green: 0.047, blue: 0.078)
    private static let inkPrimary = Color(red: 0.955, green: 0.965, blue: 0.988)
    private static let inkSecondary = Color(red: 0.66, green: 0.70, blue: 0.80)
    private static let inkTertiary = Color(red: 0.48, green: 0.53, blue: 0.63)

    private var shouldSampleTelemetry: Bool { controller.isVisible && !model.running.isEmpty }

    private var topPending: PendingRequest? {
        model.pending.values.min { ($0.createdAt ?? .distantPast, $0.key) < ($1.createdAt ?? .distantPast, $1.key) }
    }

    private var topRunningSessionId: String? {
        guard !model.running.isEmpty else { return nil }
        let running = model.sessions.filter { model.running.contains($0.id) }
        return running.first(where: { model.existingStore($0.id)?.liveTokensPerSecond() != nil })?.id
            ?? running.first(where: { model.existingStore($0.id) != nil })?.id
            ?? running.max(by: { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) })?.id
            ?? model.running.sorted().first
    }

    private var targetSessionId: String? { topPending?.sessionId ?? topRunningSessionId }
    private var targetSummary: SessionSummary? { targetSessionId.flatMap { sid in model.sessions.first { $0.id == sid } } }

    private var activeAgentId: String {
        if let p = topPending { return p.agentId }
        if let s = targetSummary { return s.agent }
        if let sid = topRunningSessionId, let st = model.existingStore(sid) { return st.agent }
        return model.agents.first?.id ?? "agy"
    }

    private var runningAgentIds: [String] {
        var seen = Set<String>(), result: [String] = []
        for sid in model.running.sorted() {
            let agent = model.sessions.first(where: { $0.id == sid })?.agent ?? model.existingStore(sid)?.agent ?? "agy"
            if seen.insert(agent).inserted { result.append(agent); if result.count == 3 { break } }
        }
        return result
    }

    private var auraColor: Color {
        topPending != nil ? Theme.attention : (!model.running.isEmpty ? AgentAura.color(for: activeAgentId) : (model.isConnected ? Theme.accent : Self.inkTertiary))
    }

    private var liveSnapshot: LiveTelemetrySnapshot? {
        _ = telemetryTick
        return topRunningSessionId.flatMap { model.existingStore($0)?.liveTelemetrySnapshot() }
    }

    var body: some View {
        let expanded = controller.isExpanded
        let shape = RoundedRectangle(cornerRadius: expanded ? 20 : 16, style: .continuous)

        VStack(spacing: 0) {
            Group {
                if expanded {
                    expandedCard.transition(Motion.swap)
                } else {
                    compactCapsule.transition(Motion.swap)
                }
            }
            .background { obsidianSurface(shape: shape, expanded: expanded) }
            .overlay(alignment: .top) {
                if controller.isVisible, expanded, topPending == nil, !model.running.isEmpty {
                    MacAuroraBeam(primary: AgentAura.color(for: activeAgentId), secondary: AgentAura.secondary(for: activeAgentId), height: 2.0)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(expanded ? 0.24 : 0.20), auraColor.opacity(topPending != nil ? 0.55 : 0.34), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.9
                ).allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(expanded ? 0.42 : 0.34), radius: expanded ? 12 : 8, y: expanded ? 6 : 4)
            .shadow(color: auraColor.opacity(topPending != nil ? 0.22 : 0.08), radius: expanded ? 10 : 6, y: 2)
            Spacer(minLength: 0)
        }
        .padding(.top, MacAmbientPillController.topShadowInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .task(id: shouldSampleTelemetry) {
            guard shouldSampleTelemetry else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { break }
                telemetryTick &+= 1
            }
        }
        .onAppear { syncAttentionPulse() }
        .onChange(of: controller.isVisible) { _, _ in syncAttentionPulse() }
        .onChange(of: topPending != nil) { _, _ in syncAttentionPulse() }
    }

    private func obsidianSurface(shape: RoundedRectangle, expanded: Bool) -> some View {
        ZStack {
            shape.fill(Self.obsidianBase.opacity(0.93))
            shape.fill(RadialGradient(colors: [auraColor.opacity(expanded ? 0.18 : 0.20), .clear], center: .topLeading, startRadius: 4, endRadius: expanded ? 200 : 110))
            shape.fill(LinearGradient(colors: [.white.opacity(0.09), .white.opacity(0.02), .clear], startPoint: .top, endPoint: .bottom))
        }
    }

    // MARK: - Compact Pill

    private var compactCapsule: some View {
        Button { controller.openSession(targetSessionId) } label: {
            HStack(spacing: 7) {
                if let pending = topPending {
                    pulsingIndicator(color: Theme.attention)
                    AgentIcon(agent: pending.agentId, size: 13)
                    Text(compactPendingLabel(for: pending)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                } else if !model.running.isEmpty {
                    runningOrbCluster
                    equalizerIndicator(tint: auraColor, height: 11)
                    Text(compactRunningLabel).font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Self.inkPrimary).contentTransition(.numericText()).lineLimit(1)
                } else {
                    orbitIdleDot
                    Text(model.isConnected ? String(localized: "Leash · Ready") : String(localized: "Leash · Offline"))
                        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Self.inkSecondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 118)
            .frame(height: MacAmbientPillController.compactPillHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable(scale: 0.97))
    }

    @ViewBuilder
    private func equalizerIndicator(tint: Color, height: CGFloat) -> some View {
        if controller.isVisible {
            MacLiveEqualizer(tint: tint, height: height)
        } else {
            HStack(alignment: .bottom, spacing: 2) {
                Capsule().fill(tint).frame(width: 2.2, height: height * 0.55)
                Capsule().fill(tint).frame(width: 2.2, height: height * 0.85)
                Capsule().fill(tint).frame(width: 2.2, height: height * 0.45)
            }
            .frame(height: height)
        }
    }

    private var runningOrbCluster: some View {
        let agents = runningAgentIds
        return HStack(spacing: -3) {
            ForEach(agents.isEmpty ? [activeAgentId] : agents, id: \.self) { agent in
                Circle().fill(AgentAura.color(for: agent)).frame(width: 7, height: 7)
                    .overlay(Circle().strokeBorder(Self.obsidianBase, lineWidth: 1))
            }
        }
    }

    private var orbitIdleDot: some View {
        let color = model.isConnected ? Theme.accent : Self.inkTertiary
        return ZStack {
            Circle().fill(color.opacity(0.24)).frame(width: 12, height: 12)
            Circle().fill(color).frame(width: 6, height: 6)
        }
    }

    private func pulsingIndicator(color: Color) -> some View {
        let pulsing = controller.isVisible && attentionPulse && !reduceMotion
        return ZStack {
            Circle().fill(color.opacity(pulsing ? 0.42 : 0.16)).frame(width: 13, height: 13)
                .scaleEffect(pulsing ? 1.18 : 0.85)
            Circle().fill(color).frame(width: 6.5, height: 6.5)
        }
    }

    private func compactPendingLabel(for request: PendingRequest) -> String {
        if model.pending.count > 1 { return String(localized: "Approval · \(model.pending.count)") }
        return request.isPermission ? String(localized: "Approval needed") : String(localized: "Input needed")
    }

    private var compactRunningLabel: String {
        if let tps = liveSnapshot?.instantTps ?? liveSnapshot?.displayTps, tps >= 0.5 {
            let speed = formatTps(tps)
            return model.running.count > 1 ? "\(speed) · \(model.running.count)" : speed
        }
        return String(localized: "Working · \(model.running.count)")
    }

    // MARK: - Expanded Hover Card

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            statusStrip
            if let pending = topPending { pendingActionBar(for: pending) }
        }
        .padding(.horizontal, 13).padding(.vertical, 12)
        .frame(width: MacAmbientPillController.expandedCardWidth, alignment: .leading)
    }

    private var headerRow: some View {
        HStack(spacing: 9) {
            Button { controller.openSession(targetSessionId) } label: {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(auraColor.opacity(0.16)).frame(width: 28, height: 28)
                            .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(auraColor.opacity(0.35), lineWidth: 0.8) }
                        AgentIcon(agent: activeAgentId, size: 15)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headerTitle).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                        HStack(spacing: 5) {
                            Text(model.agentLabel(activeAgentId)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(auraColor).lineLimit(1)
                            if let subtitle = headerSubtitle {
                                Text(verbatim: "·").font(.system(size: 10.5)).foregroundStyle(Self.inkTertiary)
                                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Self.inkSecondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    if let countBadge = extraCountBadge {
                        Text(verbatim: countBadge).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Self.inkSecondary)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.08), in: Capsule())
                    }
                    Image(systemName: "arrow.up.forward").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Self.inkTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 0.99))

            Button { controller.togglePinned() } label: {
                Image(systemName: controller.alwaysShow ? "pin.fill" : "pin").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(controller.alwaysShow ? Theme.accent : Self.inkTertiary).frame(width: 22, height: 22)
                    .background(Color.white.opacity(controller.alwaysShow ? 0.12 : 0.05), in: Circle())
            }
            .buttonStyle(.pressable)
            .help(controller.alwaysShow ? String(localized: "Unpin Ambient Pill (⌘⇧P)") : String(localized: "Pin Ambient Pill (⌘⇧P)"))
        }
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            if let pending = topPending {
                let cmd = pendingCommandPreview(for: pending)
                Image(systemName: pending.isPermission ? "hand.raised.fill" : "questionmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.attention)
                Text(cmd ?? pending.toolTitle)
                    .font(cmd != nil ? .system(size: 11, design: .monospaced) : .system(size: 11.5))
                    .foregroundStyle(Self.inkPrimary.opacity(0.92)).lineLimit(2).truncationMode(.tail)
                Spacer(minLength: 0)
            } else if !model.running.isEmpty {
                equalizerIndicator(tint: auraColor, height: 11)
                Text(runningStatusDescription).font(.system(size: 11.5)).foregroundStyle(Self.inkPrimary.opacity(0.90)).lineLimit(1)
                Spacer(minLength: 4)
                if let badge = runningMetricBadge {
                    Text(verbatim: badge).font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(auraColor).contentTransition(.numericText()).lineLimit(1)
                }
            } else {
                orbitIdleDot
                Text(idleStatusDescription).font(.system(size: 11.5)).foregroundStyle(Self.inkSecondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.7) }
    }

    @ViewBuilder
    private func pendingActionBar(for request: PendingRequest) -> some View {
        if request.isPermission {
            let quick = quickPermissionOptions(for: request)
            HStack(spacing: 8) {
                pillActionButton(title: String(localized: "Deny"), icon: "xmark", fg: Theme.danger, bg: Theme.danger.opacity(0.15), border: Theme.danger.opacity(0.32)) {
                    model.answerPermission(request, optionId: quick.deny?.id, kind: quick.deny?.kind ?? "reject_once")
                }
                pillActionButton(title: String(localized: "Allow"), icon: "checkmark", fg: Color(red: 0.03, green: 0.14, blue: 0.08), bg: Theme.success) {
                    if let allow = quick.allow {
                        model.answerPermission(request, optionId: allow.id, kind: allow.kind)
                    } else {
                        controller.openSession(request.sessionId)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                pillActionButton(title: String(localized: "Decline"), fg: Self.inkSecondary, bg: Color.white.opacity(0.08)) {
                    model.answerElicitation(request, action: "decline")
                }
                pillActionButton(title: String(localized: "Answer in Leash"), trailingIcon: "arrow.up.forward", fg: Self.inkPrimary, bg: Theme.accent) {
                    controller.openSession(request.sessionId)
                }
            }
        }
    }

    private func pillActionButton(
        title: String, icon: String? = nil, trailingIcon: String? = nil,
        fg: Color, bg: Color, border: Color? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                if let trailingIcon { Image(systemName: trailingIcon).font(.system(size: 10, weight: .bold)) }
            }
            .foregroundStyle(fg).frame(maxWidth: .infinity).frame(height: 28)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if let border { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(border, lineWidth: 0.8) }
            }
        }
        .buttonStyle(.pressable)
    }

    // MARK: - Formatting & Extraction Helpers

    private var headerTitle: String {
        targetSummary?.displayTitle
            ?? targetSessionId.flatMap { model.existingStore($0)?.title }.flatMap { $0.isEmpty ? nil : $0 }
            ?? (topPending != nil ? String(localized: "Approval Requested") : (!model.running.isEmpty ? String(localized: "Active Session") : "Leash"))
    }

    private var headerSubtitle: String? {
        if let folder = targetSummary?.folderName, !folder.isEmpty { return folder }
        if let sub = topPending?.subagent, !sub.label.isEmpty { return sub.label }
        return model.isConnected ? nil : String(localized: "Disconnected")
    }

    private var extraCountBadge: String? {
        model.pending.count > 1 ? "+\(model.pending.count - 1)" : (model.running.count > 1 ? String(localized: "\(model.running.count) active") : nil)
    }

    private var runningStatusDescription: String {
        if let sid = topRunningSessionId, let store = model.existingStore(sid) {
            if let toolTitle = activeToolDescription(in: store) { return toolTitle }
            if let sub = store.runningSubagents.last {
                return String(localized: "Subagent · \(sub.title ?? sub.agentType ?? String(localized: "Subagent"))")
            }
            if let snap = liveSnapshot {
                switch snap.phase {
                case .streaming: return snap.outputTokens > 0 ? String(localized: "Streaming · \(compactNumber(snap.outputTokens)) tok") : String(localized: "Streaming response…")
                case .tools: return String(localized: "Running tool…")
                case .thinking: return String(localized: "Thinking…")
                }
            }
        }
        return String(localized: "Agent working…")
    }

    private var runningMetricBadge: String? {
        if let tps = liveSnapshot?.instantTps ?? liveSnapshot?.displayTps, tps >= 0.5 { return formatTps(tps) }
        if let elapsed = liveSnapshot?.elapsedSeconds, elapsed >= 1 { return durationText(elapsed) }
        if let sid = topRunningSessionId, let start = model.turnStarts[sid], Date().timeIntervalSince(start) >= 1 {
            return durationText(Date().timeIntervalSince(start))
        }
        return nil
    }

    private var idleStatusDescription: String {
        guard model.isConnected else { return String(localized: "Waiting for bridge connection") }
        let n = model.agents.filter(\.isReady).count
        if n == 1 { return String(localized: "1 agent ready · Click to open") }
        if n > 1 { return String(localized: "\(n) agents ready · Click to open") }
        return String(localized: "Connected · Click to open")
    }

    private func activeToolDescription(in store: ChatStore) -> String? {
        for entry in store.entries.reversed() {
            if case .message(let m) = entry, m.role == .user { return nil }
            if case .stats = entry { return nil }
            if case .tool(let t) = entry, !t.isStepsTool, t.status == "in_progress" || t.status == "pending" || t.status.isEmpty {
                return t.title.isEmpty ? t.commandPreview : t.title
            }
        }
        return nil
    }

    private static let commandPreviewKeys = ["command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern"]

    private func pendingCommandPreview(for request: PendingRequest) -> String? {
        guard request.isPermission, let toolCall = request.params["toolCall"] else { return nil }
        let input = toolCall["rawInput"].flatMap { $0.isNull ? nil : $0 }
            ?? toolCall["args"].flatMap { $0.isNull ? nil : $0 }
        guard let input else { return nil }
        for key in Self.commandPreviewKeys {
            if let value = input[key]?.string, !value.isEmpty { return value }
        }
        return nil
    }

    private func quickPermissionOptions(for request: PendingRequest) -> (allow: (id: String, kind: String)?, deny: (id: String, kind: String)?) {
        let opts = (request.params["options"]?.array ?? []).compactMap { o -> (id: String, kind: String)? in
            o["optionId"]?.string.map { ($0, o["kind"]?.string ?? "") }
        }
        let allow = opts.first { $0.kind == "allow_once" } ?? opts.first { $0.kind.hasPrefix("allow") && $0.kind != "allow_always" } ?? opts.first { $0.kind.hasPrefix("allow") }
        let deny = opts.first { $0.kind == "reject_once" } ?? opts.first { !$0.kind.hasPrefix("allow") }
        return (allow, deny)
    }

    private func formatTps(_ tps: Double) -> String { tps >= 10 ? String(format: "%.0f tok/s", tps) : String(format: "%.1f tok/s", tps) }

    private func syncAttentionPulse() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { attentionPulse = false }
        guard controller.isVisible, topPending != nil, !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) { attentionPulse = true }
    }
}
