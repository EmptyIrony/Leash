#if os(iOS)
import SwiftUI

/// Lightweight floating Liquid Glass confirmation pill for iPhone actions (Copy, Path Copied, etc.).
/// Non-blocking (`allowsHitTesting(false)`), springs in crisply at the top safe area and dismisses automatically.
@Observable
@MainActor
final class IOSToastCenter {
    static let shared = IOSToastCenter()

    struct Toast: Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
    }

    private(set) var current: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, systemImage: String = "checkmark") {
        let toast = Toast(message: message, systemImage: systemImage)
        withAnimation(Motion.quick) {
            current = toast
        }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.35))
            guard !Task.isCancelled, let self, self.current?.id == toast.id else { return }
            withAnimation(Motion.quick) {
                self.current = nil
            }
        }
    }
}

struct IOSToastOverlay: View {
    private var center: IOSToastCenter { .shared }

    var body: some View {
        ZStack(alignment: .top) {
            if let toast = center.current {
                HStack(spacing: 6) {
                    Image(systemName: toast.systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.success)
                    Text(verbatim: toast.message)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                .padding(.top, 8)
                .transition(Motion.pop)
                .id(toast.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .animation(Motion.quick, value: center.current)
    }
}
#endif
