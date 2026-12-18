#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Holographic Orbit Debrief Sheet (iOS)

/// Native iOS sheet presenting `IOSDailyReceiptCard` with touch-drag 3D holographic tilt,
/// 3x Retina clipboard copy, and 1-tap system PNG share.
struct IOSDailyReceiptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct TiltState: Equatable {
        var active = false
        var pointer = CGPoint(x: 0.5, y: 0.5)
    }

    @State private var period: UsagePeriod
    @State private var report: UsageReport?
    @State private var loading = false
    @GestureState private var tiltState = TiltState()
    @State private var cardSize = CGSize(width: 356, height: 460)
    @State private var copiedFeedback = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var shareItem: ShareablePNG?
    @State private var lastExportedURL: URL?

    private static let maxTilt: Double = 10.0
    private static let exportWidth: CGFloat = 380

    init(initialPeriod: UsagePeriod = .today) {
        _period = State(initialValue: initialPeriod == .days7 ? .days7 : .today)
    }

    private var activeReport: UsageReport? {
        (report?.period == period ? report : nil) ?? model.usageReports[period]
    }
    private var canExport: Bool { activeReport != nil }

    private var activeTilt: Bool { tiltState.active && !reduceMotion }
    private var pointer: CGPoint { tiltState.pointer }
    private var tiltX: Double { activeTilt ? -(pointer.y - 0.5) * 2 * Self.maxTilt : 0 }
    private var tiltY: Double { activeTilt ? (pointer.x - 0.5) * 2 * Self.maxTilt : 0 }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 14) {
                    periodHeader
                    holographicStage
                    Text("Hold & drag card to inspect holographic sheen")
                        .font(.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 14)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
                    .background(.ultraThinMaterial)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bgBase.ignoresSafeArea())
            .navigationTitle("Orbit Debrief")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: period) { await load(period) }
        .onChange(of: period) { _, _ in
            Haptics.selection()
        }
        .onDisappear {
            copyResetTask?.cancel()
            cleanupExportedTemp()
        }
        .sheet(item: $shareItem, onDismiss: { cleanupExportedTemp() }) { item in
            IOSReceiptActivitySheet(items: [item.url]) {
                cleanupExportedTemp()
            }
        }
    }

    // MARK: - Period Picker & Status

    private var periodHeader: some View {
        VStack(spacing: 8) {
            Picker("Period", selection: $period) {
                Text("Today").tag(UsagePeriod.today)
                Text("7 Days").tag(UsagePeriod.days7)
            }
            .pickerStyle(.segmented)

            if loading && activeReport == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Syncing orbital telemetry…")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            } else if let err = model.usageError, activeReport == nil {
                Text(verbatim: err)
                    .font(.caption)
                    .foregroundStyle(Theme.attention)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Interactive 3D Card Stage

    private var holographicStage: some View {
        let shadowX = activeTilt ? -(pointer.x - 0.5) * 16 : 0
        let shadowY = activeTilt ? 18 - (pointer.y - 0.5) * 8 : 12
        return IOSDailyReceiptCard(
            report: activeReport,
            period: period,
            pointer: pointer,
            tilting: activeTilt,
            forExport: false
        )
        .frame(maxWidth: 390)
        .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.55)
        .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
        .shadow(
            color: Color.black.opacity(activeTilt ? 0.42 : 0.28),
            radius: activeTilt ? 24 : 16,
            x: shadowX,
            y: shadowY
        )
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in
            if sz.width > 1, sz.height > 1 { cardSize = sz }
        }
        .animation(tiltState.active ? nil : .spring(response: 0.42, dampingFraction: 0.68), value: tiltState)
        .gesture(
            LongPressGesture(minimumDuration: 0.10)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                .updating($tiltState) { value, state, _ in
                    switch value {
                    case .first(true):
                        state.active = true
                    case .second(true, let drag):
                        state.active = true
                        if let loc = drag?.location {
                            let nx = min(max(loc.x / max(cardSize.width, 1), 0), 1)
                            let ny = min(max(loc.y / max(cardSize.height, 1), 0), 1)
                            state.pointer = CGPoint(x: nx, y: ny)
                        }
                    default: break
                    }
                }
                .onEnded { _ in
                    Haptics.impact(.soft, intensity: 0.40)
                }
        )
    }

    // MARK: - Glass Action Bar

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button(action: copyImage) {
                Label(
                    copiedFeedback ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy Image"),
                    systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(copiedFeedback ? Theme.success : Theme.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .tint(copiedFeedback ? Theme.success : nil)
            .disabled(!canExport)

            Button(action: sharePNG) {
                Label("Share PNG", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(Theme.accent)
            .disabled(!canExport)
        }
    }

    // MARK: - Telemetry Loading & 3x Export

    private func load(_ target: UsagePeriod) async {
        loading = true
        defer { if period == target { loading = false } }
        if let fetched = await model.refreshUsage(period: target), period == target {
            report = fetched
        }
    }

    @MainActor
    private func renderExportImage() -> UIImage? {
        let exportView = IOSDailyReceiptCard(
            report: activeReport,
            period: period,
            pointer: CGPoint(x: 0.22, y: 0.14),
            tilting: false,
            forExport: true
        )
        .frame(width: Self.exportWidth)
        .padding(14)
        .background(
            Color(red: 0.025, green: 0.030, blue: 0.048),
            in: RoundedRectangle(cornerRadius: 30, style: .continuous)
        )
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: exportView)
        renderer.scale = 3.0
        return renderer.uiImage
    }

    @MainActor
    private func copyImage() {
        guard let image = renderExportImage() else { return }
        Platform.copy(image: image)
        Haptics.success()
        copyResetTask?.cancel()
        withAnimation(Motion.quick) { copiedFeedback = true }
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { copiedFeedback = false }
        }
    }

    @MainActor
    private func sharePNG() {
        guard let image = renderExportImage(), let data = image.pngData() else { return }
        let slug = period == .days7 ? "7d" : "today"
        let stamp = IOSReceiptFormatting.fileStamp(activeReport?.generatedDate ?? Date())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("leash-orbit-debrief-\(slug)-\(stamp).png")
        do {
            cleanupExportedTemp()
            try data.write(to: url, options: .atomic)
            lastExportedURL = url
            Haptics.impact(.light)
            shareItem = ShareablePNG(url: url)
        } catch {
            Haptics.error()
        }
    }

    private func cleanupExportedTemp() {
        if let url = lastExportedURL {
            try? FileManager.default.removeItem(at: url)
            lastExportedURL = nil
        }
    }
}

private struct ShareablePNG: Identifiable {
    let id = UUID()
    let url: URL
}

private struct IOSReceiptActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in onComplete?() }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
