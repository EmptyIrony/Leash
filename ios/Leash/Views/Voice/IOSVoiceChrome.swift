#if os(iOS)
import SwiftUI

// MARK: - Composer Voice Status Strip

/// Compact status bar rendered inside the iOS composer slab while actively capturing audio.
/// Shows real-time state (connecting / listening / finalizing) and a 1-tap language switcher.
struct IOSVoiceStatusBar: View {
    let ownerID: String
    @Binding var draft: String
    var tint: Color = Theme.accent
    var onError: (String) -> Void = { _ in }

    private var voice: IOSVoiceInput { .shared }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if voice.isFinalizing {
                    ActivitySpinner(size: 12, color: tint)
                    Text("正在整理标点…")
                        .foregroundStyle(tint)
                } else if voice.isConnecting {
                    ActivitySpinner(size: 12, color: Theme.danger)
                    Text("正在连接 AI Studio…")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 6, height: 6)
                        .scaleEffect(0.85 + voice.audioLevel * 0.45)
                        .shadow(color: Theme.danger.opacity(0.55), radius: 3)
                        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                    Text(verbatim: voice.geminiMode == .smart ? "AI Studio · 智能整理" : "AI Studio · 逐字转写")
                        .foregroundStyle(Theme.danger)
                }
            }
            .font(.caption.weight(.medium))
            .lineLimit(1)

            Spacer(minLength: 6)

            if !voice.isFinalizing {
                Button {
                    voice.switchLocale(
                        currentDraft: draft,
                        onUpdate: { updated in draft = updated },
                        onError: onError
                    )
                } label: {
                    Text(verbatim: voice.localeChoice.shortLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.danger.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("切换语音识别语言")
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .animation(Motion.quick, value: voice.isConnecting)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

// MARK: - Composer Microphone / Waveform Stop Button

/// Compact 34pt mic button that morphs into a live sound-reactive waveform stop pill while recording.
struct IOSVoiceButton: View {
    let ownerID: String
    @Binding var draft: String
    var enabled: Bool = true
    var onStartCapture: () -> Void = {}
    var onError: (String) -> Void = { _ in }
    var onMissingApiKey: () -> Void = {}

    private var voice: IOSVoiceInput { .shared }
    private var activeHere: Bool { voice.isActivelyCapturing(for: ownerID) }

    var body: some View {
        Button {
            if !activeHere {
                onStartCapture()
            }
            voice.toggle(
                ownerID: ownerID,
                currentDraft: draft,
                onUpdate: { updated in draft = updated },
                onError: onError,
                onMissingApiKey: onMissingApiKey
            )
        } label: {
            HStack(spacing: 5) {
                if activeHere {
                    if voice.isFinalizing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        IOSVoiceMeter(level: voice.audioLevel)
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                    }
                } else {
                    Image(systemName: "mic.fill")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(activeHere ? Color.white : (voice.hasGeminiApiKey ? Theme.textSecondary : Theme.textTertiary))
            .padding(.horizontal, activeHere ? 11 : 0)
            .frame(minWidth: 34, minHeight: 34)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(IOSVoiceButtonChrome(recording: activeHere))
        .disabled((!enabled && !activeHere) || voice.isFinalizing)
        .accessibilityLabel(activeHere ? Text("停止语音输入") : Text("语音输入"))
        .animation(Motion.quick, value: activeHere)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

private struct IOSVoiceButtonChrome: ViewModifier {
    let recording: Bool
    func body(content: Content) -> some View {
        if recording {
            content.glassEffect(.regular.tint(Theme.danger.opacity(0.85)).interactive(), in: .capsule)
        } else {
            content
        }
    }
}

/// Real microphone-reactive 4-bar waveform (moves strictly with real voice amplitude).
private struct IOSVoiceMeter: View {
    let level: CGFloat
    private let weights: [CGFloat] = [0.55, 1.0, 0.78, 0.45]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(.white)
                    .frame(width: 2.2, height: max(3.5, min(14, 3.5 + level * 11.5 * w)))
            }
        }
        .frame(height: 14)
        .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.72), value: level)
    }
}

#endif
