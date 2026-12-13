import Observation
import SwiftUI

// MARK: - Toast feedback (subtle floating Liquid Glass pill at top-center)

@Observable
@MainActor
final class MacToastCenter {
    static let shared = MacToastCenter()

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let message: String
        let systemImage: String
        let tint: Color
    }

    private(set) var current: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, systemImage: String = "checkmark.circle.fill", tint: Color = Theme.accent) {
        dismissTask?.cancel()
        withAnimation(Motion.layout) {
            current = Toast(message: message, systemImage: systemImage, tint: tint)
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { self?.current = nil }
        }
    }
}

struct MacToastOverlay: View {
    private var center: MacToastCenter { .shared }

    var body: some View {
        ZStack(alignment: .top) {
            if let toast = center.current {
                HStack(spacing: 8) {
                    Image(systemName: toast.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(toast.tint)
                    Text(verbatim: toast.message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                .padding(.top, 12)
                .transition(Motion.banner)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}
