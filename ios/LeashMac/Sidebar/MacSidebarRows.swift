import SwiftUI

// MARK: - Spatial Conversation Row (Comfortable 13pt Size + Clean Level-2 Nesting)

struct MacConversationRow: View {
    let session: SessionSummary
    let showAgent: Bool
    let nested: Bool
    let draft: String?
    let unread: Bool
    let selected: Bool
    var inOtherPane: Bool = false
    let folderLabel: String?
    let selectionNS: Namespace.ID
    let onSelect: () -> Void
    let onOpenInSplit: () -> Void
    let onToggleUnread: () -> Void

    @State private var hovered = false

    private var aura: Color { AgentAura.color(for: session.agent) }
    private var needsYou: Bool { session.pendingCount > 0 }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                // Clean, proportional leading glyph (bare icon when nested so child never visually outweighs its folder)
                Group {
                    if needsYou {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.attention)
                    } else if session.running {
                        MacLiveEqualizer(tint: aura, height: 11)
                    } else {
                        AgentIcon(agent: session.agent, size: nested ? 14.5 : 15)
                    }
                }
                .frame(width: nested ? 18 : 24, height: nested ? 18 : 24)
                .background {
                    if !nested {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(needsYou ? Theme.attention.opacity(0.16) : (session.running ? aura.opacity(0.14) : Theme.macHoverBg))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if unread && !needsYou {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 6, height: 6)
                                .transition(Motion.pop)
                        }
                        Text(session.displayTitle)
                            .font(.system(size: 13, weight: selected || unread ? .semibold : (nested ? .regular : .medium)))
                            .foregroundStyle(selected || unread ? Theme.textPrimary : Theme.textPrimary.opacity(nested ? 0.88 : 0.96))
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        if let folderLabel {
                            Text(verbatim: folderLabel)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        if let draft, !draft.isEmpty {
                            Text("Draft: \(draft)")
                                .foregroundStyle(Theme.attention)
                                .lineLimit(1)
                        } else if let thread = session.thread {
                            Label(thread, systemImage: "arrow.triangle.branch")
                                .foregroundStyle(Theme.accent)
                                .lineLimit(1)
                        } else if let d = session.updatedAt {
                            if folderLabel != nil { Text(verbatim: "·").foregroundStyle(Theme.textTertiary) }
                            Text(d, format: .relative(presentation: .named))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                }

                Spacer(minLength: 4)

                if needsYou {
                    Text("\(session.pendingCount)")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Theme.attention, in: .capsule)
                } else if inOtherPane {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .help(Text("已在另一分屏中打开"))
                } else if session.lockedBy != nil {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.macSelectedBg)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(aura.opacity(0.3), lineWidth: 0.85)
                        }
                        .matchedGeometryEffect(id: "macSidebarSelection", in: selectionNS)
                } else if needsYou {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.attention.opacity(hovered ? 0.13 : 0.07))
                } else if hovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.macHoverBg)
                }
            }
            .overlay(alignment: .leading) {
                if selected {
                    Capsule()
                        .fill(aura)
                        .frame(width: 2.5, height: 16)
                        .padding(.leading, 2)
                        .matchedGeometryEffect(id: "macSidebarAccentBar", in: selectionNS)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .contextMenu {
            Button(action: onOpenInSplit) {
                Label("在分屏中打开", systemImage: "rectangle.split.1x2")
            }
            Divider()
            Button(action: onToggleUnread) {
                if unread { Label("Mark as Read", systemImage: "envelope.open.fill") }
                else { Label("Mark as Unread", systemImage: "envelope.badge.fill") }
            }
        }
    }
}

/// Level-3 quiet tertiary disclosure aligned cleanly under nested conversation rows.
struct MacSidebarShowMoreButton: View {
    let total: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("展开全部 \(total) 条")
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(hovered ? Theme.accent : Theme.textTertiary)
            .padding(.horizontal, 8)
            .frame(height: 28, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
    }
}

/// Level-1 Project Folder Header: clearly larger & stronger (14pt Semibold) than nested Level-2 rows (13pt Regular).
struct MacFolderSectionHeader: View {
    let title: String
    let isGeneral: Bool
    let count: Int
    let open: Bool
    let runningCount: Int
    let unreadCount: Int
    let creating: Bool
    let canCreate: Bool
    let searching: Bool
    let canCollapseAll: Bool
    let canExpandAll: Bool
    let onToggle: () -> Void
    let onQuickNew: () -> Void
    let onCollapseAll: () -> Void
    let onExpandAll: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 10)
                    Image(systemName: isGeneral ? "tray.fill" : "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(isGeneral ? Theme.textSecondary : Theme.accent.opacity(0.88))
                    Text(verbatim: title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !open {
                        if runningCount > 0 { MacLiveEqualizer(tint: Theme.running, height: 10) }
                        if unreadCount > 0 {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                                .transition(Motion.pop)
                        }
                    }
                    if !hovered && !creating {
                        Text(count, format: .number)
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                            .contentTransition(.numericText())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if creating {
                ProgressView().controlSize(.mini).frame(width: 22, height: 22)
            } else if hovered && canCreate {
                Button(action: onQuickNew) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22, height: 22)
                        .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.pressable)
                .help(Text("New conversation in \(title)"))
                .transition(Motion.pop)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .macHover(cornerRadius: 8)
        .padding(.top, open ? 8 : 2)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .animation(Motion.quick, value: open)
        .contextMenu {
            if canCreate {
                Button("New Conversation in \(title)", systemImage: "square.and.pencil", action: onQuickNew)
                Divider()
            }
            if !searching {
                Button("Collapse All", systemImage: "rectangle.compress.vertical", action: onCollapseAll)
                    .disabled(!canCollapseAll)
                Button("Expand All", systemImage: "rectangle.expand.vertical", action: onExpandAll)
                    .disabled(!canExpandAll)
            }
        }
    }
}
