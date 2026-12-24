import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// What can be taken out of a report, for the toolbar of whoever shows it.
struct ProjectReportMenu: View {
    let projectId: String
    let reportId: String

    private var projects: ProjectsModel { .shared }

    private var picture: ProjectReportPicture? {
        guard let report = projects.fullReports[reportId] else { return nil }
        let project = projects.project(projectId)
        return ProjectReportPicture(report: report, name: project?.name ?? "", tint: project?.tint ?? .indigo)
    }

    var body: some View {
        Menu {
            if let picture { items(picture) }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .disabled(picture == nil)
        .help(Text("Share"))
    }

    @ViewBuilder private func items(_ picture: ProjectReportPicture) -> some View {
        ShareLink(item: picture, preview: SharePreview(picture.report.head.title, image: picture)) {
            Label("Share as Image", systemImage: "photo")
        }
        Button {
            if let image = picture.image() { Platform.copy(image: image); confirm() }
        } label: { Label("Copy Image", systemImage: "photo.on.rectangle") }
        Button {
            Platform.copy(Self.markdown(picture.report))
            confirm()
        } label: { Label("Copy as Markdown", systemImage: "doc.on.doc") }
        #if os(macOS)
        Divider()
        Button { save(picture) } label: { Label("Save Image…", systemImage: "square.and.arrow.down") }
        #endif
    }

    private func confirm() {
        Haptics.success()
        #if os(macOS)
        MacToastCenter.shared.show(String(localized: "Copied"), systemImage: "doc.on.doc.fill", tint: Theme.success)
        #endif
    }

    /// The coordinator's words and numbers, as it wrote them.
    static func markdown(_ r: ProjectReport) -> String {
        var parts = ["# " + r.head.title]
        if !r.head.headline.isEmpty { parts.append("> " + r.head.headline.replacingOccurrences(of: "\n", with: "\n> ")) }
        if !r.metrics.isEmpty { parts.append(r.metrics.map { "- \($0.label): **\($0.value)**" }.joined(separator: "\n")) }
        if !r.body.isEmpty { parts.append(r.body) }
        return parts.joined(separator: "\n\n") + "\n"
    }

    #if os(macOS)
    private func save(_ picture: ProjectReportPicture) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "leash-report-\(ReceiptFormatting.fileStamp(Date(ms: picture.report.head.at))).png"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try picture.png().write(to: url, options: .atomic)
                    MacToastCenter.shared.show(String(localized: "Image saved"), systemImage: "arrow.down.circle.fill", tint: Theme.success)
                } catch {
                    MacToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
                }
            }
        }
    }
    #endif
}
