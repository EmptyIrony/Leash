import SwiftUI

/// The line under the bubble of a message that is not in the transcript yet: "Waiting to send · Discard".
struct OutgoingCaption: View {
    let note: OutgoingMessage.Note
    /// The conversation can take it now (a shell command runs only on a working link).
    let canSend: Bool
    let send: () -> Void
    let discard: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            switch note {
            case .sending: Text("Sending…")
            case .waiting: Text("Waiting to send")
            case .notSent: Text("Not sent")
            case .unsure: Text("May not have been sent")
            }
            if note == .notSent || note == .unsure {
                dot
                button("Send", action: send).disabled(!canSend)
            }
            if note != .sending {
                dot
                button("Discard", action: discard)
            }
        }
        #if os(macOS)
        .font(Theme.MacFont.meta)
        #else
        .font(.caption)
        #endif
        .foregroundStyle(Theme.textTertiary)
    }

    static let iosMinTapHeight: CGFloat = 44
    static let iosTapPadV: CGFloat = 15

    private var dot: some View { Text(verbatim: "·").accessibilityHidden(true) }

    /// A word to tap; its hit area is larger than the word without making the line taller.
    private func button(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(.medium)
                .foregroundStyle(Theme.accent)
                #if os(iOS)
                .padding(.vertical, Self.iosTapPadV).padding(.horizontal, 6)
                .frame(minHeight: Self.iosMinTapHeight)
                #else
                .padding(.vertical, 4).padding(.horizontal, 3)
                #endif
                .contentShape(Rectangle())
        }
        #if os(iOS)
        .buttonStyle(.pressable)
        .padding(.vertical, -Self.iosTapPadV).padding(.horizontal, -6)
        #else
        .buttonStyle(.plain)
        .padding(.vertical, -4).padding(.horizontal, -3)
        #endif
    }
}
