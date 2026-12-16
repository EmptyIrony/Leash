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

    @State private var period: UsagePeriod
    @State private var report: UsageReport?
    @State private var loading = false
    @State private var pointer = CGPoint(x: 0.5, y: 0.5)
    @State private var tilting = false
    @State private var cardSize = CGSize(width: 356, height: 460)
    @State private var copiedFeedback = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var shareItem: ShareablePNG?

    private static let maxTilt: Double = 10.0
    private static let exportWidth: CGFloat = 380
    private static let emerald = Color(red: 0.23, green: 0.86, blue: 0.58)

    init(initialPeriod: UsagePeriod = .today) {
        _period = State(initialValue: initialPeriod == .days7 ? .days7 : .today)
    }

    private var activeReport: UsageReport? {
        (report?.period == period ? report : nil) ?? model.usageReports[period]
    }

    private var activeTilt: Bool { tilting && !reduceMotion }
    private var tiltX: Double { activeTilt ? -(pointer.y - 0.5) * 2 * Self.maxTilt : 0 }
    private var tiltY: Double { activeTilt ? (pointer.x - 0.5) * 2 * Self.maxTilt : 0 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                periodHeader
                Spacer(minLength: 0)
                holographicStage
                Text("Drag card to inspect holographic sheen")
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
                Spacer(minLength: 0)
                actionBar
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 16)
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
            LeashSoundEngine.shared.play(.swap)
        }
        .onDisappear { copyResetTask?.cancel() }
        .sheet(item: $shareItem) { item in
            IOSReceiptActivitySheet(items: [item.url])
                .presentationDetents([.medium, .large])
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
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let nx = min(max(value.location.x / max(cardSize.width, 1), 0), 1)
                    let ny = min(max(value.location.y / max(cardSize.height, 1), 0), 1)
                    withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.82)) {
                        pointer = CGPoint(x: nx, y: ny)
                        tilting = true
                    }
                }
                .onEnded { _ in
                    Haptics.impact(.soft, intensity: 0.45)
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.66)) {
                        tilting = false
                        pointer = CGPoint(x: 0.5, y: 0.5)
                    }
                }
        )
    }

    // MARK: - Glass Action Bar

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button(action: copyImage) {
                Label(
                    copiedFeedback ? "Copied" : "Copy Image",
                    systemImage: copiedFeedback ? "checkmark" : "doc.on.doc"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(copiedFeedback ? Self.emerald : Theme.textPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .tint(copiedFeedback ? Self.emerald : nil)

            Button(action: sharePNG) {
                Label("Share PNG", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(Theme.accent)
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
        LeashSoundEngine.shared.play(.approve)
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
        let stamp = IOSReceiptFormatting.fileStamp(activeReport?.generatedAt ?? Date())
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("leash-orbit-debrief-\(slug)-\(stamp).png")
        do {
            try data.write(to: url, options: .atomic)
            Haptics.impact(.light)
            shareItem = ShareablePNG(url: url)
        } catch {
            Haptics.error()
        }
    }
}

private struct ShareablePNG: Identifiable {
    let id = UUID()
    let url: URL
}

private struct IOSReceiptActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
