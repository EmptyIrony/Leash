import SwiftUI

/// One collapsible row per agent turn: sculpted Orbit telemetry pill while live, calming into a quiet summary line when done.
struct ActivityRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    let group: ActivityGroup
    let store: ChatStore
    var blocked = false
    var turnStartedAt: Date?
    var openFile: (String) -> Void

    /// The glyph column and the gap after it — shared across live header, live segment beacon, and finished summary.
    #if os(macOS)
    private static let glyphColumn: CGFloat = 18
    private static let liveMatrixSize: CGFloat = 16
    #else
    private static let glyphColumn: CGFloat = 18
    private static let liveMatrixSize: CGFloat = 17
    #endif
    private static let glyphSpacing: CGFloat = 8

    /// A finished turn on the Mac is one line: "✓ Worked for 22s · ran 1 command ⌄".
    private var inlineSummary: Bool {
        #if os(macOS)
        return !group.live
        #else
        return false
        #endif
    }

    private var expanded: Bool { store.expandedGroups.contains(group.id) }
    private var hasSteps: Bool { group.hasVisibleSteps }
    private var hasExpandableSteps: Bool { !group.visibleTools.isEmpty || !group.subagents.isEmpty }
    private var canExpand: Bool { !group.live || hasExpandableSteps || expanded }
    private var isPureThinking: Bool { group.live && !blocked && !hasSteps && !group.answerFollows }
    /// While a live turn's timeline is unfolded, checklists render inline at each plan refresh instead of
    /// duplicating under the top header (tapping the top pill still lets the user peek there if scrolled up).
    private var hasInlineLiveChecklist: Bool { group.live && !expanded }
    private var showChecklist: Bool {
        hasInlineLiveChecklist
            ? store.isLiveHeaderChecklistExpanded(groupID: group.id)
            : store.isChecklistExpanded(groupID: group.id, live: group.live)
    }
    /// When a finished activity row has no turn duration, its summary becomes the primary header line directly.
    private var doneTitleIsSummary: Bool { group.stats?.durationMs == nil && !group.summary.isEmpty }
    /// Finished turns show their summary sub-line on iOS; live turns carry their primary status inside the Orbit pill.
    private var showsSubLine: Bool { !group.live && !doneTitleIsSummary }

    var body: some View {
        let checklist = group.visibleChecklist
        let completedCount = checklist.reduce(0) { $0 + ($1.status == "completed" ? 1 : 0) }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if isPureThinking {
                    RoseWaitView(
                        label: String(localized: "status.thinking", defaultValue: "Thinking", comment: "Waiting status label beside the rose figure while the agent is thinking"),
                        labelSize: 13,
                        startedAt: turnStartedAt
                    )
                    .padding(.vertical, 2)
                    .transition(.opacity.animation(.easeOut(duration: StreamTokens.waitFadeOutSeconds)))
                    Spacer(minLength: 4)
                } else if group.live {
                    liveHeaderButton
                        .transition(Motion.swap)
                    Spacer(minLength: 4)
                } else {
                    doneHeaderButton
                        .transition(doneTransition)
                }

                if !checklist.isEmpty {
                    checklistButton(checklist, completedCount: completedCount)
                }
            }

            if showChecklist && !checklist.isEmpty {
                ChecklistView(steps: checklist).padding(.leading, Self.glyphColumn + Self.glyphSpacing)
                    .transition(Motion.reveal)
            }

            if expanded {
                StepList(rows: StepRowModel.build(group.steps), live: group.live, store: store,
                         translateThoughts: store.isGeminiTurn(group), openFile: openFile)
                    .padding(.leading, 8)
                    .transition(Motion.reveal)
            }
        }
        .padding(.vertical, 2)
        .animation(Motion.quick, value: group.live)
        .animation(Motion.quick, value: blocked)
        .animation(Motion.quick, value: hasSteps)
        .animation(Motion.quick, value: group.liveAction)
        .animation(Motion.disclose, value: checklist.isEmpty)
        .animation(Motion.quick, value: completedCount)
        .haptic(.increase, trigger: completedCount) { old, new in group.live && new > old }
    }

    private var liveHeaderButton: some View {
        Button {
            guard canExpand else { return }
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if expanded { store.expandedGroups.remove(group.id) } else { store.expandedGroups.insert(group.id) }
            }
        } label: {
            HStack(alignment: .center, spacing: Self.glyphSpacing) {
                ZStack {
                    if blocked {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.attention)
                            .symbolEffect(.pulse, options: .repeating)
                            .transition(Motion.pop)
                    } else {
                        LiveDots(size: Self.liveMatrixSize)
                            .transition(Motion.swap)
                    }
                }
                .frame(width: Self.glyphColumn, height: Self.glyphColumn)

                HStack(alignment: .center, spacing: 6) {
                    liveLabel
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let start = turnStartedAt {
                        Text(verbatim: "·")
                            .foregroundStyle(Theme.textTertiary.opacity(0.75))
                        liveTimer(since: start)
                    }

                    if hasExpandableSteps || expanded {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .transition(Motion.pop)
                    }
                }
            }
            #if os(macOS)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .macHover(cornerRadius: 6)
            .padding(.horizontal, -6)
            #else
            .padding(.vertical, 2)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .allowsHitTesting(canExpand)
    }

    @ViewBuilder private var liveLabel: some View {
        let ink = blocked ? Theme.attention : Theme.textPrimary.opacity(scheme == .dark ? 0.68 : 0.70)
        Group {
            if blocked {
                Text("Waiting for your approval")
            } else if isPureThinking {
                ZStack(alignment: .leading) {
                    Text(group.liveAction).id(group.liveAction).transition(Motion.swap)
                }
            } else {
                Text("Working")
            }
        }
        #if os(macOS)
        .font(Theme.MacFont.activityHeader)
        #else
        .font(.subheadline.weight(.medium))
        #endif
        .foregroundStyle(ink)
        .shimmer(!blocked, leadingInset: 30)
    }

    @ViewBuilder private func liveTimer(since start: Date) -> some View {
        #if os(iOS)
        if IOSPowerPolicy.shared.isActive {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let secs = tl.date.timeIntervalSince(start).rounded()
                Text(durationText(secs))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText(countsDown: false))
                    .animation(Motion.quick, value: secs)
            }
        } else {
            Text(durationText(Date().timeIntervalSince(start).rounded()))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        #else
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let secs = tl.date.timeIntervalSince(start).rounded()
            Text(durationText(secs))
                .font(Theme.MacFont.meta.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText(countsDown: false))
                .animation(Motion.quick, value: secs)
        }
        #endif
    }

    private var doneHeaderButton: some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if expanded { store.expandedGroups.remove(group.id) } else { store.expandedGroups.insert(group.id) }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Self.glyphSpacing) {
                doneGlyph.frame(width: Self.glyphColumn)
                VStack(alignment: .leading, spacing: 3) {
                    #if os(macOS)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        doneText
                            .font(Theme.MacFont.activityHeader)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        if inlineSummary && !doneTitleIsSummary && !group.summary.isEmpty {
                            Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
                            Text(group.summary)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .transition(Motion.swap)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .font(Theme.MacFont.activityDetail)
                    #else
                    HStack(spacing: 4) {
                        doneText
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    #endif
                    if showsSubLine && !inlineSummary {
                        subLine
                            #if os(macOS)
                            .font(Theme.MacFont.activityDetail)
                            #else
                            .font(.footnote)
                            #endif
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .transition(Motion.swap)
                    }
                }
                Spacer(minLength: 6)
            }
            #if os(macOS)
            // one hoverable line, its glyph still flush with the reading rail
            .padding(.vertical, 4).padding(.horizontal, 6)
            .macHover(cornerRadius: 6)
            .padding(.horizontal, -6)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    private func checklistButton(_ checklist: [ChecklistStep], completedCount: Int) -> some View {
        Button {
            Haptics.selection()
            withAnimation(Motion.disclose) {
                if hasInlineLiveChecklist {
                    store.toggleLiveHeaderChecklist(groupID: group.id)
                } else {
                    store.toggleChecklist(groupID: group.id, live: group.live)
                }
            }
        } label: {
            HStack(spacing: 5) {
                RingGauge(fraction: Double(completedCount) / Double(max(1, checklist.count)), size: 13, lineWidth: 1.8, tint: group.live ? Theme.accent : Theme.textTertiary)
                Text("\(completedCount)/\(checklist.count) steps")
                    #if os(macOS)
                    .font(Theme.MacFont.meta.monospacedDigit())
                    #else
                    .font(.footnote.monospacedDigit())
                    #endif
                    .contentTransition(.numericText())
                    .foregroundStyle(Theme.textSecondary)
            }
            #if os(macOS)
            .padding(.vertical, 4)
            #else
            .padding(.vertical, 2)
            #endif
        }
        .buttonStyle(.pressable)
    }

    private var doneGlyph: some View {
        Image(systemName: glyphName)
            .font(glyphFont)
            .foregroundStyle(glyphColor)
            .contentTransition(glyphSwap)
            .accessibilityLabel(glyphLabel ?? Text(verbatim: ""))
            .accessibilityHidden(glyphLabel == nil)
    }

    /// The header already says working / worked; only failure and a stop need saying.
    private var glyphLabel: Text? {
        if group.live { return nil }
        if group.failedCount > 0 { return Text("Failed") }
        if group.stats?.stopReason == "cancelled" { return Text("Stopped") }
        return nil
    }

    private var glyphName: String {
        if group.failedCount > 0 { return "exclamationmark.circle" }
        if group.stats?.stopReason == "cancelled" { return "stop.circle" }
        return "checkmark.circle"
    }

    private var glyphColor: Color {
        group.failedCount > 0 ? Theme.attention : Theme.textTertiary
    }

    #if os(macOS)
    private var glyphFont: Font { .system(size: 13) }
    #else
    private var glyphFont: Font { .footnote }
    #endif

    private var glyphSwap: ContentTransition { reduceMotion ? .opacity : .symbolEffect(.replace) }

    /// Working → done is one calm swap: the live pill blurs away, then the summary resolves in a beat later.
    private var doneTransition: AnyTransition {
        .asymmetric(insertion: Motion.swap.animation(Motion.quick.delay(0.12)), removal: Motion.swap)
    }

    @ViewBuilder private var doneText: some View {
        if let ms = group.stats?.durationMs {
            Text("Worked for \(durationText(Double(ms) / 1000))") + (group.failedCount > 0 ? Text(" · \(group.failedCount) failed") : Text(verbatim: ""))
        } else if !group.summary.isEmpty {
            Text(group.summary) + (group.failedCount > 0 ? Text(" · \(group.failedCount) failed") : Text(verbatim: ""))
        } else {
            if group.visibleTools.count == 1 { Text("1 step") } else { Text("\(group.visibleTools.count) steps") }
        }
    }

    /// Summary line under finished iOS headers.
    private var subLine: some View {
        let line: String = group.summary.isEmpty ? " " : group.summary + "  ›"
        return ZStack(alignment: .leading) {
            Text(line).id(line).transition(Motion.swap)
        }
        .foregroundStyle(Theme.textTertiary)
        .animation(Motion.quick, value: line)
    }
}

/// One collapsible run of tools/subagents between thoughts or agent messages: "✓ Used 2 tools ⌄" once done,
/// or the live action with a breathing Orbit beacon while running.
struct SegmentRow: View {
    let segment: StepSegment
    let store: ChatStore
    var blocked = false                  // an approval waits: the header says so, this line holds still
    var openFile: (String) -> Void

    private static let glyphColumn: CGFloat = 18
    private static let glyphSpacing: CGFloat = 8
    private var open: Bool { store.expandedGroups.contains(segment.id) }

    var body: some View {
        let rows = StepRowModel.build(segment.steps)
        let active = segment.liveLine != nil
        let failed = segment.failedCount
        let line = segment.liveLine ?? segment.summary
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Haptics.selection()
                withAnimation(Motion.disclose) {
                    if open { store.expandedGroups.remove(segment.id) } else { store.expandedGroups.insert(segment.id) }
                }
            } label: {
                HStack(alignment: .center, spacing: Self.glyphSpacing) {
                    leadingGlyph(active: active, failed: failed)
                        .frame(width: Self.glyphColumn)
                    HStack(alignment: .center, spacing: 5) {
                        if active {
                            // the active line cross-fades as the agent moves to its next action
                            ZStack(alignment: .leading) {
                                Text(line).id(line).transition(Motion.swap)
                            }
                            #if os(macOS)
                            .font(Theme.MacFont.activityDetail)
                            #else
                            .font(.footnote)
                            #endif
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .shimmer(!blocked, leadingInset: 26)
                        } else {
                            Text("\(segment.summary)\(failed > 0 ? String(localized: " · \(failed) failed") : "")")
                                #if os(macOS)
                                .font(Theme.MacFont.activityHeader)
                                #else
                                .font(.footnote.weight(.medium))
                                #endif
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if !rows.isEmpty {
                            Image(systemName: "chevron.down")
                                #if os(macOS)
                                .font(.system(size: 10, weight: .semibold))
                                #else
                                .font(.caption2.weight(.semibold))
                                #endif
                                .foregroundStyle(Theme.textTertiary)
                                .rotationEffect(.degrees(open ? 180 : 0))
                        }
                    }
                    Spacer(minLength: 6)
                }
                #if os(macOS)
                .padding(.vertical, 4).padding(.horizontal, 6)
                .macHover(cornerRadius: 6)
                .padding(.horizontal, -6)
                #else
                .frame(minHeight: 24)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable(scale: 1))
            .disabled(rows.isEmpty)

            if open && !rows.isEmpty {
                StepList(rows: rows, live: active, store: store, translateThoughts: store.isGemini, openFile: openFile)
                    .padding(.leading, 8)
                    .transition(Motion.reveal)
            }
        }
        .animation(Motion.quick, value: line)
        .animation(Motion.quick, value: active)
    }

    @ViewBuilder private func leadingGlyph(active: Bool, failed: Int) -> some View {
        if active && !blocked {
            OrbitLiveBeacon(size: 4.5)
                .transition(Motion.pop)
        } else if active {
            Circle()
                .fill(Theme.attention.opacity(0.75))
                .frame(width: 5, height: 5)
        } else {
            Image(systemName: failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
                #if os(macOS)
                .font(.system(size: 13))
                #else
                .font(.footnote)
                #endif
                .foregroundStyle(failed > 0 ? Theme.attention : Theme.textTertiary)
        }
    }
}

/// An agent thought lifted directly into the transcript timeline so reasoning and progress notes stay visible
