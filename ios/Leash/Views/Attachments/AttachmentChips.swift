import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import ImageIO
#if os(macOS)
import Quartz
#endif


// MARK: - QuickLook

#if os(iOS)
/// QLPreviewController without a navigation controller of its own, so the sheet's toolbar is the only one.
struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        return c
    }

    func updateUIViewController(_ c: QLPreviewController, context: Context) {
        if context.coordinator.url != url { context.coordinator.url = url; c.reloadData() }
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
#else
/// The Mac's Quick Look preview, inline in the sheet.
struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }
}
#endif

// MARK: - Chips

/// An attachment in a sent message (or one the agent handed back): tap opens it, with Share / Save to Files there.
struct FileChip: View {
    let ref: FileRef
    #if os(macOS)
    var fill: Color = Theme.macSunkenBg
    #else
    var fill: Color = Theme.accent.opacity(0.16)
    #endif
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    @State private var open = false

    var body: some View {
        Button { if !ref.isHere { open = true } } label: {
            #if os(macOS)
            // a compact desktop chip on the sunken surface, hairline-bordered
            HStack(spacing: 8) {
                Image(systemName: ref.symbol).font(.system(size: 15)).foregroundStyle(Theme.accent).frame(width: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: ref.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    if let size = ref.size { Text(verbatim: FileRef.sizeText(size)).font(.system(size: 11)).foregroundStyle(Theme.textSecondary) }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(minHeight: 38)
            .frame(maxWidth: 280, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            #else
            HStack(spacing: 10) {
                Image(systemName: ref.symbol).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: ref.name).font(.footnote.weight(.medium)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    if let size = ref.size { Text(verbatim: FileRef.sizeText(size)).font(.caption2).foregroundStyle(Theme.textSecondary) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minHeight: 44)
            .frame(maxWidth: 260, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            #endif
        }
        .buttonStyle(.pressable)
        .contextMenu {
            Button { open = true } label: { Label("Open", systemImage: "eye") }
            #if os(macOS)
            ShowInFinderButton(path: ref.path, agent: agent, sessionId: session)
            #endif
            Button { Platform.copy(ref.path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
        }
        .accessibilityLabel(Text("Attachment \(ref.name)"))
        .accessibilityHint(Text("Opens the file"))
        .sheet(isPresented: $open) { FileViewer(path: ref.path, agent: agent, sessionId: session) }
    }
}

/// A picked file in the composer strip, next to the photo thumbnails.
struct ComposerFileChip: View {
    let file: PendingFile
    var uploading = false
    var remove: () -> Void

    private var chipSymbol: String {
        file.isDirectory ? "folder.fill" : FileRef.symbol(for: file.name)
    }

    @MainActor private var chipSubtitle: String {
        #if os(macOS)
        if let mapped = file.mappedHostPath {
            return MacAttachmentMapper.compactFolderLabel(for: mapped, macHome: MacWorkspaceMapper.macHome)
        }
        #endif
        if let size = file.size { return FileRef.sizeText(size) }
        return file.isDirectory ? String(localized: "Folder") : ""
    }

    var body: some View {
        HStack(spacing: 8) {
            #if os(macOS)
            Image(systemName: chipSymbol).font(.system(size: 17)).foregroundStyle(Theme.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: file.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                if !chipSubtitle.isEmpty {
                    Text(verbatim: chipSubtitle).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            #else
            Image(systemName: chipSymbol).font(.system(size: 22)).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.name).font(.footnote.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
                if !chipSubtitle.isEmpty {
                    Text(verbatim: chipSubtitle).font(.caption2).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            #endif
            Spacer(minLength: 0)
        }
        .padding(.leading, 10).padding(.trailing, 14)
        #if os(macOS)
        .frame(width: 168, height: 44)
        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
        #else
        .frame(width: 168, height: 56)
        .background(Color.tertiaryFill, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        #endif
        .opacity(uploading ? 0.5 : 1)
        .overlay { if uploading { ProgressView() } }
        .overlay(alignment: .topTrailing) {
            if !uploading {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white, Color.black.opacity(0.6))
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .offset(x: 4, y: -4)
                .accessibilityLabel(Text("Remove \(file.name)"))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Images and files that came as content blocks of a message (not as markdown).
struct MessageAttachments: View {
    let images: [ImageSource]
    let files: [FileRef]
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { i, image in
                TranscriptImage(source: image, number: i + 1)
            }
            ForEach(files) { f in FileChip(ref: f) }
        }
    }
}
