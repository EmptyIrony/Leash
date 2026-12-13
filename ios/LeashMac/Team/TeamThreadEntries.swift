import SwiftUI

/// An agent's words in the timeline: flush with the reading rail like an answer in a conversation; a handoff note
/// sits in a sunken card with the agent's colour on its edge. A Copy button shows on hover, on the footer line.
struct TeamAgentEntry: View {
    let who: String
    let name: String
    let at: Date
    let text: String
    let work: String?
    let note: Bool

    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        let aura = AgentAura.color(for: who)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: who, size: 16)
                Text(verbatim: name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                if note {
                    Label("Handoff note", systemImage: "doc.text.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(aura)
                        .padding(.horizontal, 7).padding(.vertical, 1.5)
                        .background(aura.opacity(0.14), in: .capsule)
                }
                Text(at, format: .dateTime.hour().minute()).font(Theme.MacFont.meta).foregroundStyle(Theme.textTertiary)
            }
            MarkdownView(text: text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(note ? 14 : 0)
                .background {
                    if note {
                        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        shape.fill(Theme.macSunkenBg)
                            .overlay(alignment: .leading) {
                                Capsule().fill(AgentAura.gradient(for: who))
                                    .frame(width: 3)
                                    .padding(.vertical, 8)
                                    .padding(.leading, 4)
                            }
                            .overlay { shape.strokeBorder(aura.opacity(0.35), lineWidth: 1) }
                    }
                }
            HStack(spacing: 8) {
                if let work {
                    Label(work, systemImage: "wrench.and.screwdriver")
                        .labelStyle(.titleAndIcon)
                        .font(Theme.MacFont.activityDetail)
                        .foregroundStyle(Theme.textTertiary)
                    Spacer(minLength: 0)
                    copyButton
                } else {
                    copyButton
                    Spacer(minLength: 0)
                }
            }
            .frame(minHeight: 24)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var copyButton: some View {
        Button {
            Platform.copy(text)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                Text(copied ? "Copied" : "Copy response")
            }
            .font(Theme.MacFont.meta)
            .foregroundStyle(copied ? Theme.success : Theme.textTertiary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, work == nil ? -6 : 0)
        .opacity(hovering || copied ? 1 : 0)
        .allowsHitTesting(hovering || copied)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: copied)
        .help("Copy response")
        .accessibilityLabel("Copy response")
    }
}

// The thread's timeline gets the holder's words only when its turn ends, so while it works this row says so: for how
// long, and what it is doing right now, read from its conversation's live steps. Clicking it switches to the in-place
// Live Session view instead of jumping away from Team.
struct TeamWorkingRow: View {
    let agent: String
    let name: String
    let sessionID: String?
    var openLive: () -> Void

    @Environment(AppModel.self) private var model
    @State private var followed: ChatStore?

    var body: some View {
        let store = sessionID.flatMap { model.existingStore($0) }
        let live = store.flatMap(Self.liveLine)
        let started = sessionID.flatMap { model.turnStarts[$0] } ?? store?.turnStartedAt
        let aura = AgentAura.color(for: agent)
        Button(action: openLive) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    AgentIcon(agent: agent, size: 16)
                    Text("\(name) is working…")
                        .font(.system(size: 13, weight: .semibold))
                        .shimmer()
                    if let started {
                        Text(started, style: .timer)
                            .font(.system(size: 11.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                    if sessionID != nil {
                        Spacer(minLength: 4)
                        Text("Inspect Live →")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(aura)
                    }
                }
                if let live {
                    HStack(spacing: 6) {
                        Text(verbatim: "❯")
                            .font(Theme.MacFont.stepMono.weight(.bold))
                            .foregroundStyle(aura)
                        Text(verbatim: live)
                            .font(Theme.MacFont.stepMono)
                            .foregroundStyle(Theme.codeInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .contentTransition(.opacity)
                            .animation(Motion.quick, value: live)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.codeBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(12)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(aura.opacity(0.35), lineWidth: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sessionID == nil)
        .help(Text("Watch \(name)’s live session inside this inspector"))
        .task(id: sessionID) {
            if let f = followed { model.unwatch(f); followed = nil }
            guard let sid = sessionID else { return }
            let s = model.store(for: sid)
            if !s.attached, s.entries.isEmpty, !model.sessions.contains(where: { $0.id == sid }) { s.agent = agent }
            followed = s
            model.watch(s)
            if !s.attached { await model.attach(s) }
        }
        .onDisappear {
            if let f = followed { model.unwatch(f); followed = nil }
        }
    }

    /// The current action of the turn still going, or the last thing it said along the way.
    private static func liveLine(_ s: ChatStore) -> String? {
        guard s.running else { return nil }
        for item in s.displayItems().reversed() {
            switch item {
            case .segment(let seg):
                if let line = seg.liveLine { return line }
            case .answer(let m):
                let line = m.text.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .thought(let m):
                let source = (ThoughtTranslator.shared.enabled ? m.translatedText : nil) ?? m.text
                let line = source.split(whereSeparator: \.isNewline).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let line { return String(line).trimmingCharacters(in: .whitespaces) }
            case .user:
                return nil
            default:
                continue
            }
        }
        return nil
    }
}
