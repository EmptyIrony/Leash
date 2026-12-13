import SwiftUI

// MARK: - Split View Tab (Dual Live Conversation on Portrait Top/Bottom OR Landscape Left/Right!)

struct MacSplitConversationTab: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    let primarySessionId: String
    let isBottomDocked: Bool
    var onSwapToPrimary: ((String) -> Void)?

    private var candidateSessions: [SessionSummary] {
        model.sessions.filter { $0.id != primarySessionId }
    }

    private var activeSplitSession: SessionSummary? {
        if let id = navigation.splitSessionId, id != primarySessionId,
           let found = model.sessions.first(where: { $0.id == id }) {
            return found
        }
        return candidateSessions.first(where: \.running) ?? candidateSessions.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact sub-bar to choose which second conversation runs in this split pane + 1-click Swap!
            HStack(spacing: 8) {
                if let current = activeSplitSession {
                    Menu {
                        ForEach(candidateSessions.prefix(16)) { s in
                            Button {
                                navigation.splitSessionId = s.id
                            } label: {
                                HStack {
                                    Text(verbatim: "\(s.displayTitle) · \(model.folderTitle(s.cwd, agent: s.agent).title)")
                                    if s.id == current.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            AgentIcon(agent: current.agent, size: 13)
                            Text(current.displayTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            if current.running {
                                MacLiveEqualizer(tint: AgentAura.color(for: current.agent), height: 9)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .macHover(cornerRadius: 6)
                        .contentShape(Rectangle())
                    }
                    .customLabelMenu()

                    Spacer(minLength: 4)

                    if let onSwapToPrimary {
                        Button {
                            let oldPrimary = primarySessionId
                            let nextPrimary = current.id
                            navigation.splitSessionId = oldPrimary
                            onSwapToPrimary(nextPrimary)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isBottomDocked ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("对调")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .macHover(cornerRadius: 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(Text(isBottomDocked ? "上下对调主副会话" : "左右对调主副会话"))
                    }
                } else {
                    Text("双屏对比")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.macSunkenBg.opacity(0.6))

            Rectangle().fill(Theme.macHairline).frame(height: 1)

            if let target = activeSplitSession {
                ChatView(
                    store: model.store(for: target.id),
                    openSession: { id in navigation.splitSessionId = id },
                    embedded: true,
                    onInspectFile: { path in navigation.inspectFile(path) },
                    onInspectChanges: { changes in navigation.inspectChanges(changes) }
                )
                .id(target.id)
            } else {
                ContentUnavailableView {
                    Label("暂无其他会话可分屏", systemImage: isBottomDocked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                } description: {
                    Text("开启第二个对话后，可以在这里上下或左右同时盯两个 Agent 干活。")
                }
            }
        }
    }
}
