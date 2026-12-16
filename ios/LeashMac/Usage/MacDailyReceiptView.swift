import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Daily Cyber Receipt Sheet

/// Modal collector's sheet presenting an interactive 3D-tilting Holographic Daily Cyber Receipt
/// for Today or 7 Days, with 2x Retina PNG clipboard copy and file export.
struct MacDailyReceiptSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var period: UsagePeriod
    @State private var report: UsageReport?
    @State private var loading = false
    @State private var pointer = CGPoint(x: 0.5, y: 0.5)
    @State private var hovering = false
    @State private var cardSize = CGSize(width: 440, height: 520)
    @State private var copiedFeedback = false
    @State private var copyResetTask: Task<Void, Never>?

    static let cardWidth: CGFloat = 440
    private static let maxTilt: Double = 5.5

    init(initialPeriod: UsagePeriod = .today) { _period = State(initialValue: initialPeriod == .days7 ? .days7 : .today) }
    private var activeReport: UsageReport? { (report?.period == period ? report : nil) ?? model.usageReports[period] }
    private var tiltX: Double { hovering && !reduceMotion ? -(pointer.y - 0.5) * 2 * Self.maxTilt : 0 }
    private var tiltY: Double { hovering && !reduceMotion ? (pointer.x - 0.5) * 2 * Self.maxTilt : 0 }

    var body: some View {
        VStack(spacing: 0) {
            MacSheetHeader("Orbit Debrief", cancelShortcut: true, close: { dismiss() }) {
                Picker("Period", selection: $period) { Text("Today").tag(UsagePeriod.today); Text("7 Days").tag(UsagePeriod.days7) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 148)
            } subtitle: {
                if loading && activeReport == nil { Text("Syncing orbital telemetry…") }
                else if let err = model.usageError, activeReport == nil { Text(verbatim: err) }
                else { Text("Hover to tilt · 2x Retina PNG") }
            }
            Divider().overlay(Theme.hairline)
            stage.padding(.horizontal, 40).padding(.vertical, 20).frame(maxWidth: .infinity).background(Theme.bgSunken.opacity(0.55))
            MacSheetFooter {
                if loading {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Refreshing telemetry…").foregroundStyle(Theme.textSecondary) }
                } else if let r = activeReport {
                    Text("Updated \(r.generatedAt.formatted(.relative(presentation: .named)))")
                } else {
                    Text("2x Retina PNG export")
                }
            } actions: {
                Button(action: copyCard) {
                    Label(copiedFeedback ? "Copied" : "Copy Card", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(copiedFeedback ? Theme.success : Theme.textPrimary)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Theme.bgRaised, in: Capsule())
                        .overlay { Capsule().strokeBorder(copiedFeedback ? Theme.success.opacity(0.45) : Theme.macHairline, lineWidth: 1) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressable).keyboardShortcut("c", modifiers: .command)
                Button(action: savePNG) {
                    Label("Save PNG…", systemImage: "square.and.arrow.down")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Theme.bgRaised, in: Capsule())
                        .overlay { Capsule().strokeBorder(Theme.macHairline, lineWidth: 1) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressable).keyboardShortcut("s", modifiers: .command)
                Button { dismiss() } label: {
                    Text("Done")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 30)
                        .background(Theme.accent, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.pressable).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 528).fixedSize(horizontal: false, vertical: true).background(Theme.bgBase)
        .task(id: period) { await load(period) }
        .onChange(of: period) { _, _ in LeashSoundEngine.shared.play(.swap) }
        .onDisappear { copyResetTask?.cancel() }
    }

    private var stage: some View {
        let activeHover = hovering && !reduceMotion
        let shadowX = activeHover ? -(pointer.x - 0.5) * 12 : 0
        return ZStack {
            MacDailyReceiptCard(report: activeReport, period: period, pointer: pointer, hovering: activeHover, forExport: false)
                .frame(width: Self.cardWidth)
                .environment(\.colorScheme, .dark)
                .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.48)
                .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.48)
                .shadow(color: .black.opacity(hovering ? 0.34 : 0.24), radius: hovering ? 22 : 16, x: shadowX, y: hovering ? 14 : 12)
                .animation(hovering ? .interactiveSpring(response: 0.18, dampingFraction: 0.84) : .spring(response: 0.46, dampingFraction: 0.72), value: pointer)
                .animation(.spring(response: 0.42, dampingFraction: 0.78), value: hovering)
        }
        .frame(width: Self.cardWidth)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in if sz.width > 1, sz.height > 1 { cardSize = sz } }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let loc):
                pointer = CGPoint(x: min(max(loc.x / max(cardSize.width, 1), 0), 1), y: min(max(loc.y / max(cardSize.height, 1), 0), 1))
                if !hovering { hovering = true }
            case .ended:
                hovering = false
                pointer = CGPoint(x: 0.5, y: 0.5)
            }
        }
    }

    private func load(_ target: UsagePeriod) async {
        loading = true
        defer { if period == target { loading = false } }
        if let fetched = await model.refreshUsage(period: target), period == target { report = fetched }
    }

    // MARK: - 2x Retina Export

    @MainActor
    private func renderExportCGImage() -> CGImage? {
        let card = MacDailyReceiptCard(report: activeReport, period: period, pointer: CGPoint(x: 0.22, y: 0.14), hovering: false, forExport: true)
            .frame(width: Self.cardWidth).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2.0
        var cg: CGImage?
        if let dark = NSAppearance(named: .darkAqua) { dark.performAsCurrentDrawingAppearance { cg = renderer.cgImage } } else { cg = renderer.cgImage }
        return cg
    }

    @MainActor
    private func copyCard() {
        guard let cg = renderExportCGImage() else { return }
        let nsImage = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([nsImage])
        LeashSoundEngine.shared.play(.approve)
        MacToastCenter.shared.show(String(localized: "Receipt card copied"), systemImage: "doc.on.doc.fill", tint: Theme.success)
        copyResetTask?.cancel()
        withAnimation(Motion.quick) { copiedFeedback = true }
        copyResetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { copiedFeedback = false }
        }
    }

    @MainActor
    private func savePNG() {
        guard let cg = renderExportCGImage(), let pngData = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]; panel.canCreateDirectories = true; panel.isExtensionHidden = false
        panel.nameFieldStringValue = "leash-orbit-debrief-\(period == .days7 ? "7d" : "today")-\(ReceiptFormatting.fileStamp(activeReport?.generatedAt ?? Date())).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try pngData.write(to: url, options: .atomic)
                    LeashSoundEngine.shared.play(.approve)
                    MacToastCenter.shared.show(String(localized: "Saved PNG receipt"), systemImage: "arrow.down.circle.fill", tint: Theme.success)
                } catch {
                    MacToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
                }
            }
        }
    }
}
