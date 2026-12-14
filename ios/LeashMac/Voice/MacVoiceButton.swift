import SwiftUI

/// Compact sound-reactive waveform bars + language pill shown inside any composer bar while recording.
struct MacVoiceButton: View {
    let ownerID: String
    @Binding var draft: String
    var enabled: Bool = true
    var onFocus: () -> Void = {}

    private var voice: MacVoiceInput { .shared }
    private var activeHere: Bool { voice.isActivelyCapturing(for: ownerID) }
    private var preparingHere: Bool { activeHere && voice.isPreparingMicrophone }

    private var glassMode: VoiceGlassStyle.Mode {
        guard activeHere else { return .idle }
        return voice.isPreparingMicrophone ? .preparing : .recording
    }

    private var buttonHelpText: String {
        if preparingHere {
            if let name = voice.connectingDeviceName, !name.isEmpty {
                return "正在连接「\(name)」，点击取消 (⌘⇧M)"
            }
            return "正在连接麦克风，点击取消 (⌘⇧M)"
        }
        return activeHere ? "停止语音输入 (⌘⇧M)" : voice.activeEngineTooltip
    }

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                if activeHere && !voice.isFinalizing && !voice.isPreparingMicrophone {
                    Button {
                        voice.switchLocale(currentDraft: draft) { updated in draft = updated }
                    } label: {
                        Text(verbatim: voice.localeChoice.shortLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.danger)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 26, minHeight: 26)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(Theme.danger.opacity(0.16)).interactive(), in: .capsule)
                    .help(Text("切换语音识别语言（自动中英混说 / 中文 / English）"))
                    .transition(Motion.pop)
                }

                Button {
                    onFocus()
                    voice.toggle(ownerID: ownerID, currentDraft: draft) { updated in
                        draft = updated
                    }
                } label: {
                    HStack(spacing: 5) {
                        if activeHere {
                            if voice.isPreparingMicrophone {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                            } else if voice.isFinalizing {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                MacVoiceMeter()
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        } else {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                    .foregroundStyle(activeHere ? .white : Theme.textSecondary)
                    .padding(.horizontal, activeHere ? 10 : 0)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(VoiceGlassStyle(mode: glassMode))
                .disabled((!enabled && !activeHere) || voice.isFinalizing)
                .help(Text(buttonHelpText))
            }
        }
        .animation(Motion.quick, value: activeHere)
        .animation(Motion.quick, value: voice.isPreparingMicrophone)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

private struct VoiceGlassStyle: ViewModifier {
    enum Mode {
        case idle
        case preparing
        case recording
    }

    let mode: Mode

    func body(content: Content) -> some View {
        switch mode {
        case .idle:
            content.macHover(cornerRadius: 7)
        case .preparing:
            content.glassEffect(.regular.tint(Theme.accent.opacity(0.85)).interactive(), in: .capsule)
        case .recording:
            content.glassEffect(.regular.tint(Theme.danger.opacity(0.85)).interactive(), in: .capsule)
        }
    }
}

/// Real microphone-reactive 4-bar waveform (moves strictly with real voice amplitude — zero fake idle motion).
/// Reads `audioLevel` inside this leaf view and uses GPU `scaleEffect` so `MacVoiceButton`'s Liquid Glass never re-layouts.
private struct MacVoiceMeter: View {
    private let weights: [CGFloat] = [0.55, 1.0, 0.78, 0.45]

    var body: some View {
        let level = MacVoiceInput.shared.audioLevel
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                let targetH = max(3, min(13, 3 + level * 11 * w))
                Capsule()
                    .fill(.white)
                    .frame(width: 2, height: 13)
                    .scaleEffect(y: targetH / 13.0, anchor: .center)
            }
        }
        .frame(height: 13)
        .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.72), value: level)
    }
}
