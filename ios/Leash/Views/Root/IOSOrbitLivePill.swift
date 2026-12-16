#if os(iOS)
import SwiftUI

/// Dynamic-Island-inspired floating obsidian Liquid Glass live pill for iOS.
/// Surfaces the highest-priority background session (pending approval first, else running) not currently visible,
/// morphing on tap into an expanded card with 1-tap Allow / Deny and Open Chat actions.
struct IOSOrbitLivePill: View {
    let onOpenSession: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pillNS

    @State private var isExpanded = false
    @State private var telemetryTick = 0

    private static let obsidianFill = Color(paletteHex: 0x090C14, opacity: 0.72)
    private static let inkPrimary = Color(paletteHex: 0xF4F6FC)
    private static let inkSecondary = Color(paletteHex: 0xA8B1C7)
    private static let inkTertiary = Color(paletteHex: 0x7A849E)
    private static let commandKeys = ["command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern"]

    private var morphAnimation: Animation { reduceMotion ? Motion.layout : .spring(response: 0.36, dampingFraction: 0.78) }
    private var shouldSampleTelemetry: Bool { !model.running.isEmpty || !model.pending.isEmpty }

    private var candidate: ActivePillTarget? {
        _ = telemetryTick; _ = model.lastSeen.count
        let visible = model.visibleSessionId
        let pendingSessions = model.sessions.filter { $0.id != visible && ($0.pendingCount > 0 || !model.pendingFor($0.id).isEmpty) }
        let runningSessions = model.sessions.filter { $0.id != visible && ($0.running || model.running.contains($0.id)) }
        var ids = Set(pendingSessions.map(\.id) + runningSessions.map(\.id))
        for req in model.pending.values { if let sid = req.sessionId, sid != visible { ids.insert(sid) } }
        for sid in model.running where sid != visible { ids.insert(sid) }
        guard !ids.isEmpty else { return nil }
        let extra = max(0, ids.count - 1)

        if let s = pendingSessions.min(by: { (model.pendingFor($0.id).first?.createdAt ?? $0.updatedAt ?? .distantPast) < (model.pendingFor($1.id).first?.createdAt ?? $1.updatedAt ?? .distantPast) }) {
            return ActivePillTarget(id: s.id, agent: s.agent, title: s.displayTitle, folder: s.folderName, pending: model.pendingFor(s.id).first, isPending: true, extraCount: extra)
        }
        if let req = model.pending.values.filter({ $0.sessionId != nil && $0.sessionId != visible })
            .min(by: { ($0.createdAt ?? .distantPast, $0.key) < ($1.createdAt ?? .distantPast, $1.key) }), let sid = req.sessionId {
            return fallbackTarget(sid: sid, agent: req.agentId, fallbackTitle: String(localized: "Approval Requested"), pending: req, extra: extra)
        }
        if let s = runningSessions.first(where: { model.existingStore($0.id)?.liveTokensPerSecond() != nil })
            ?? runningSessions.first(where: { model.existingStore($0.id) != nil })
            ?? runningSessions.max(by: { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }) {
            return ActivePillTarget(id: s.id, agent: s.agent, title: s.displayTitle, folder: s.folderName, pending: nil, isPending: false, extraCount: extra)
        }
        guard let sid = model.running.sorted().first(where: { $0 != visible }) else { return nil }
        let agent = model.existingStore(sid)?.agent ?? model.agents.first?.id ?? "agy"
        return fallbackTarget(sid: sid, agent: agent, fallbackTitle: String(localized: "Active Session"), pending: nil, extra: extra)
    }

    private func fallbackTarget(sid: String, agent: String, fallbackTitle: String, pending: PendingRequest?, extra: Int) -> ActivePillTarget {
        let st = model.existingStore(sid)
        let title = st?.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackTitle
        let folder = st?.cwd.map { ($0 as NSString).lastPathComponent } ?? ""
        return ActivePillTarget(id: sid, agent: agent, title: title, folder: folder, pending: pending, isPending: pending != nil, extraCount: extra)
    }

    var body: some View {
        if let target = candidate {
            ZStack(alignment: .top) {
                if isExpanded {
                    Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { collapse() }
                }
                GlassEffectContainer(spacing: 12) {
                    if isExpanded {
                        expandedCard(for: target).glassEffectID("orbit-live-pill", in: pillNS).transition(Motion.pop)
                    } else {
                        compactCapsule(for: target).glassEffectID("orbit-live-pill", in: pillNS).transition(Motion.pop)
                    }
                }
                .padding(.top, 6).padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
            .task(id: shouldSampleTelemetry) {
                guard shouldSampleTelemetry else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(420))
                    guard !Task.isCancelled else { break }
                    telemetryTick &+= 1
                }
            }
            .onChange(of: target.id) { _, _ in if isExpanded { collapse(haptic: false) } }
            .onDisappear { isExpanded = false }
        } else {
            EmptyView()
        }
    }

    // MARK: - Compact Capsule

    private func compactCapsule(for target: ActivePillTarget) -> some View {
        let accent = target.isPending ? Theme.attention : Theme.agentTint(for: target.agent)
        return Button {
            Haptics.selection()
            withAnimation(morphAnimation) { isExpanded = true }
        } label: {
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 6.5, height: 6.5).shadow(color: accent.opacity(0.75), radius: 4)
                AgentIcon(agent: target.agent, size: 13.5)
                Text(compactStatusText(for: target))
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Self.inkPrimary).contentTransition(.numericText()).lineLimit(1)
                if target.extraCount > 0 { countBadge(target.extraCount) }
                Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Self.inkTertiary)
            }
            .padding(.horizontal, 14).frame(height: 36)
            .background(Self.obsidianFill, in: Capsule())
            .overlay(alignment: .top) { OrbitTopAuroraRim(tint: accent, isPending: target.isPending) }
            .clipShape(Capsule())
            .overlay { Capsule().strokeBorder(accent.opacity(target.isPending ? 0.45 : 0.26), lineWidth: 0.8) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
        .shadow(color: accent.opacity(target.isPending ? 0.24 : 0.12), radius: 8, y: 2)
    }

    // MARK: - Expanded Obsidian Liquid Glass Card

    private func expandedCard(for target: ActivePillTarget) -> some View {
        let accent = target.isPending ? Theme.attention : Theme.agentTint(for: target.agent)
        let cardShape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.opacity(0.18)).frame(width: 30, height: 30)
                        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(accent.opacity(0.38), lineWidth: 0.8) }
                    AgentIcon(agent: target.agent, size: 16)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Self.inkPrimary).lineLimit(1)
                    HStack(spacing: 5) {
                        Text(model.agentLabel(target.agent)).font(.system(size: 11, weight: .medium)).foregroundStyle(accent).lineLimit(1)
                        if !target.folder.isEmpty {
                            Text(verbatim: "·").foregroundStyle(Self.inkTertiary)
                            Text(target.folder).font(.system(size: 11)).foregroundStyle(Self.inkSecondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                Spacer(minLength: 4)
                if target.extraCount > 0 { countBadge(target.extraCount) }
                Button { collapse() } label: {
                    Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold)).foregroundStyle(Self.inkSecondary)
                        .frame(width: 26, height: 26).background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.pressable).accessibilityLabel(Text("Collapse"))
            }
            statusPreviewStrip(for: target, accent: accent)
            actionBar(for: target)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .frame(maxWidth: 364, alignment: .leading)
        .background(Self.obsidianFill, in: cardShape)
        .overlay(alignment: .top) { OrbitTopAuroraRim(tint: accent, isPending: target.isPending) }
        .clipShape(cardShape)
        .overlay { cardShape.strokeBorder(accent.opacity(target.isPending ? 0.44 : 0.26), lineWidth: 0.9) }
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .shadow(color: .black.opacity(0.36), radius: 18, y: 8)
        .shadow(color: accent.opacity(target.isPending ? 0.24 : 0.12), radius: 10, y: 3)
    }

    private func countBadge(_ extra: Int) -> some View {
        Text(verbatim: "+\(extra)").font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Self.inkSecondary).padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Color.white.opacity(0.10), in: Capsule())
    }

    private func statusPreviewStrip(for target: ActivePillTarget, accent: Color) -> some View {
        let stripShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 8) {
            if let pending = target.pending {
                let cmd = pendingCommandPreview(for: pending)
                Image(systemName: pending.isPermission ? "hand.raised.fill" : "questionmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.attention)
                Text(cmd ?? pending.toolTitle)
                    .font(cmd != nil ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                    .foregroundStyle(Self.inkPrimary.opacity(0.94)).lineLimit(2).truncationMode(.tail)
                Spacer(minLength: 0)
            } else {
                Circle().fill(accent).frame(width: 6.5, height: 6.5)
                Text(runningStatusDescription(for: target.id)).font(.system(size: 12)).foregroundStyle(Self.inkPrimary.opacity(0.92)).lineLimit(1)
                Spacer(minLength: 4)
                if let metric = runningMetricBadge(for: target.id) {
                    Text(verbatim: metric).font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(accent).contentTransition(.numericText()).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: stripShape)
        .overlay { stripShape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7) }
    }

    @ViewBuilder
    private func actionBar(for target: ActivePillTarget) -> some View {
        if let pending = target.pending, pending.isPermission {
            let quick = quickPermissionOptions(for: pending)
            HStack(spacing: 8) {
                actionButton(title: String(localized: "Deny"), icon: "xmark", fg: Theme.danger, bg: Theme.danger.opacity(0.16), border: Theme.danger.opacity(0.35)) {
                    model.answerPermission(pending, optionId: quick.deny?.id, kind: quick.deny?.kind ?? "reject_once")
                    if model.pendingFor(target.id).isEmpty { collapse(haptic: false) }
                }
                if let allow = quick.allow {
                    actionButton(title: String(localized: "Allow"), icon: "checkmark", fg: Color(paletteHex: 0x041F11), bg: Theme.success) {
                        model.answerPermission(pending, optionId: allow.id, kind: allow.kind)
                        LeashSoundEngine.shared.play(.approve)
                        Haptics.success()
                        if model.pendingFor(target.id).isEmpty { collapse(haptic: false) }
                    }
                }
                openChatButton(for: target.id)
            }
        } else {
            HStack(spacing: 8) {
                if let pending = target.pending {
                    actionButton(title: String(localized: "Decline"), fg: Self.inkSecondary, bg: Color.white.opacity(0.09)) {
                        model.answerElicitation(pending, action: "decline")
                        if model.pendingFor(target.id).isEmpty { collapse(haptic: false) }
                    }
                }
                openChatButton(for: target.id)
            }
        }
    }

    private func openChatButton(for sessionId: String) -> some View {
        actionButton(title: String(localized: "Open Chat"), trailingIcon: "arrow.up.forward", fg: Self.inkPrimary, bg: Theme.accent) {
            LeashSoundEngine.shared.play(.swap)
            Haptics.selection()
            withAnimation(morphAnimation) { isExpanded = false }
            onOpenSession(sessionId)
        }
    }

    private func actionButton(title: String, icon: String? = nil, trailingIcon: String? = nil, fg: Color, bg: Color, border: Color? = nil, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 4.5) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .bold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                if let trailingIcon { Image(systemName: trailingIcon).font(.system(size: 10.5, weight: .bold)) }
            }
            .foregroundStyle(fg).frame(maxWidth: .infinity).frame(height: 34)
            .background(bg, in: shape)
            .overlay { if let border { shape.strokeBorder(border, lineWidth: 0.8) } }
        }
        .buttonStyle(.pressable)
    }

    // MARK: - Helpers

    private func collapse(haptic: Bool = true) {
        guard isExpanded else { return }
        if haptic { Haptics.selection() }
        withAnimation(morphAnimation) { isExpanded = false }
    }

    private func compactStatusText(for target: ActivePillTarget) -> String {
        if let pending = target.pending { return pending.isPermission ? String(localized: "Needs Approval") : String(localized: "Input Needed") }
        if target.isPending { return String(localized: "Needs Approval") }
        if let snap = model.existingStore(target.id)?.liveTelemetrySnapshot(), let tps = snap.instantTps ?? snap.displayTps, tps >= 0.5 { return formatTps(tps) }
        return String(localized: "Working…")
    }

    private func runningStatusDescription(for sessionId: String) -> String {
        guard let store = model.existingStore(sessionId) else { return String(localized: "Working…") }
        for entry in store.entries.reversed() {
            if case .message(let m) = entry, m.role == .user { break }
            if case .stats = entry { break }
            if case .tool(let t) = entry, !t.isStepsTool, t.status == "in_progress" || t.status == "pending" || t.status.isEmpty {
                return t.title.isEmpty ? (t.commandPreview ?? String(localized: "Running tool…")) : t.title
            }
        }
        let snap = store.liveTelemetrySnapshot()
        switch snap.phase {
        case .streaming: return snap.outputTokens > 0 ? String(localized: "Streaming · \(compactNumber(snap.outputTokens)) tok") : String(localized: "Streaming…")
        case .tools: return String(localized: "Running tool…")
        case .thinking: return String(localized: "Thinking…")
        }
    }

    private func runningMetricBadge(for sessionId: String) -> String? {
        if let snap = model.existingStore(sessionId)?.liveTelemetrySnapshot() {
            if let tps = snap.instantTps ?? snap.displayTps, tps >= 0.5 { return formatTps(tps) }
            if snap.elapsedSeconds >= 1 { return durationText(snap.elapsedSeconds) }
        }
        if let start = model.turnStarts[sessionId], Date().timeIntervalSince(start) >= 1 { return durationText(Date().timeIntervalSince(start)) }
        return nil
    }

    private func pendingCommandPreview(for request: PendingRequest) -> String? {
        guard request.isPermission, let toolCall = request.params["toolCall"] else { return nil }
        let input = toolCall["rawInput"].flatMap { $0.isNull ? nil : $0 } ?? toolCall["args"].flatMap { $0.isNull ? nil : $0 }
        guard let input else { return nil }
        for key in Self.commandKeys { if let value = input[key]?.string, !value.isEmpty { return value } }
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
}

private struct ActivePillTarget {
    let id: String, agent: String, title: String, folder: String
    let pending: PendingRequest?
    let isPending: Bool
    let extraCount: Int
}

/// Living 2pt top aurora rim: amber double-heartbeat pulse when pending, flowing agent tint when running.
private struct OrbitTopAuroraRim: View {
    let tint: Color
    let isPending: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let power = IOSPowerPolicy.shared
        if reduceMotion {
            LinearGradient(colors: [tint.opacity(0.35), tint, tint.opacity(0.35)], startPoint: .leading, endPoint: .trailing)
                .frame(height: 2).allowsHitTesting(false)
        } else {
            TimelineView(.animation(minimumInterval: power.ambientFrameInterval, paused: power.pauseAmbientAnimations)) { tl in
                Canvas { ctx, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let t = tl.date.timeIntervalSinceReferenceDate
                    if isPending {
                        let c = t.truncatingRemainder(dividingBy: 1.8) / 1.8
                        let b1 = exp(-pow((c - 0.14) / 0.055, 2)), b2 = 0.78 * exp(-pow((c - 0.30) / 0.060, 2))
                        let i = min(1.0, 0.24 + 0.76 * max(b1, b2))
                        let grad = Gradient(colors: [tint.opacity(i * 0.28), tint.opacity(i), tint.opacity(i * 0.28)])
                        ctx.fill(Path(rect), with: .linearGradient(grad, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
                    } else {
                        ctx.fill(Path(rect), with: .color(tint.opacity(0.20)))
                        let c = t.truncatingRemainder(dividingBy: 2.2) / 2.2
                        let w = max(size.width * 0.46, 72), x0 = -w + (size.width + w * 2) * CGFloat(c)
                        let grad = Gradient(colors: [.clear, tint.opacity(0.92), Color.white.opacity(0.85), tint.opacity(0.92), .clear])
                        ctx.fill(Path(CGRect(x: x0, y: 0, width: w, height: size.height)),
                                 with: .linearGradient(grad, startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x0 + w, y: 0)))
                    }
                }
            }
            .frame(height: 2).allowsHitTesting(false)
        }
    }
}
#endif
