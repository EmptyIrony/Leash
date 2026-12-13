import SwiftUI

// MARK: - Content block images

/// An image block of a message or a tool result, as a tile.
struct TranscriptImage: View {
    let source: ImageSource
    /// its place among the images around it, for the file name QuickLook and Share show
    let number: Int
    var maxWidth: CGFloat = 480
    var maxHeight: CGFloat = 320
    var cornerRadius: CGFloat = Theme.Radius.row

    var body: some View {
        switch source {
        case .local(let data):
            if let ui = PlatformImage(data: data) {
                ImageTile(image: ui, data: data, name: "image-\(number).png", maxWidth: maxWidth, maxHeight: maxHeight, cornerRadius: cornerRadius)
            }
        case .remote(let image):
            RemoteImageTile(image: image, name: "image-\(number).\(image.fileExtension)", maxWidth: maxWidth, maxHeight: maxHeight,
                            cornerRadius: cornerRadius)
                .id(image.ref)   // a tile's state (its QuickLook file too) belongs to one image
        }
    }
}

/// A referenced image: fetched when this view appears (never before), given up when it goes away. Its placeholder
/// takes the loaded tile's exact size when the size is known, so nothing moves when the image arrives.
private struct RemoteImageTile: View {
    let image: RemoteImage
    let name: String
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let cornerRadius: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    @State private var loaded: LoadedImage?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        // read the cache here too: a lazy row scrolled back in shows the image in its first layout
        let shown = loaded ?? RemoteImageLoader.shared.cached(image.ref)
        let size = image.pixelSize ?? RemoteImageLoader.shared.knownSize(image.ref)
        // a ZStack, not a Group: the task must outlive the switch between placeholder, failure and tile
        ZStack {
            if let shown {
                ImageTile(image: shown.thumbnail, data: shown.data, name: name, pixelSize: shown.pixelSize,
                          maxWidth: maxWidth, maxHeight: maxHeight, cornerRadius: cornerRadius)
            } else if let failure {
                // over the placeholder's footprint, so failing and retrying don't move the transcript
                placeholder(size).hidden()
                ImageFailureRow(title: String(localized: "Image"), reason: failure, retry: { attempt += 1 })
            } else {
                placeholder(size)
            }
        }
        .task(id: attempt) { await load() }
        // a failure from a dropped link, or from a bridge that restarted and had not loaded the conversation again
        .onChange(of: model.isConnected) { _, connected in if connected && failure != nil { attempt += 1 } }
        .onChange(of: model.attachCount) { _, _ in if failure != nil { attempt += 1 } }
    }

    @ViewBuilder private func placeholder(_ size: CGSize?) -> some View {
        if let size {
            ImageFit(pixelSize: size, maxWidth: maxWidth, maxHeight: maxHeight) {
                ImageLoadingBox(cornerRadius: cornerRadius)
            }
        } else {
            ImageLoadingBox(cornerRadius: cornerRadius).frame(maxWidth: maxWidth).frame(height: 180)
        }
    }

    /// Runs on every appearance, so a failed image is asked for again when it comes back on screen.
    private func load() async {
        if let c = RemoteImageLoader.shared.cached(image.ref) { loaded = c; return }
        guard loaded == nil, let session else { return }
        failure = nil
        do {
            loaded = try await RemoteImageLoader.shared.image(image.ref, sessionId: session, agent: agent, link: model.link)
        } catch {
            if !Task.isCancelled && !(error is CancellationError) { failure = error.localizedDescription }
        }
    }
}

/// The size of an image tile: the image's pixels as points, never upscaled, fitted into the caps and the width offered.
/// The loaded tile and its placeholder both use it.
struct ImageFit: Layout {
    let pixelSize: CGSize
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return .zero }
        let width = min(maxWidth, proposal.width ?? maxWidth)
        let scale = max(0, min(1, width / pixelSize.width, maxHeight / pixelSize.height))
        return CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// An image on its way.
struct ImageLoadingBox: View {
    var cornerRadius: CGFloat = Theme.Radius.row

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(Color.secondaryFill)
            .overlay { ProgressView() }
            .accessibilityLabel(Text("Loading image"))
    }
}

/// An image that could not be loaded: what, why, and Retry (plus Open for a file on the agent's host).
struct ImageFailureRow: View {
    let title: String
    let reason: String
    var open: (() -> Void)? = nil
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.attention)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.footnote.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(reason).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
            Spacer()
            if let open { Button("Open", action: open).font(.footnote) }
            Button("Retry", action: retry).font(.footnote)
        }
        .padding(12)
        .frame(maxWidth: 480, alignment: .leading)
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
    }
}

// MARK: - Inline images

/// Loaded inline images per agent|conversation|src, so a lazy transcript doesn't refetch or jump while scrolling.
@MainActor
final class InlineImageCache {
    static let shared = InlineImageCache()
    var images: [String: (image: PlatformImage, data: Data, name: String)] = [:]
    /// when each key was last fetched: agents rewrite the same file (screenshot.png), so a copy older than this is refetched
    var fetchedAt: [String: Date] = [:]
    /// recent failures (reason, when), so scrolling past a path that doesn't exist (yet) doesn't refetch it every time
    var failed: [String: (reason: String, at: Date)] = [:]
    static let fresh: TimeInterval = 30
}

/// An image from a markdown answer: `![alt](src)` (remote, data:, or a path on the agent's host), or a path the
/// agent merely mentions (`quiet`: rendered only when it loads, so a false match never shows an error tile).
struct MarkdownImage: View {
    let src: String
    var alt: String = ""
    var quiet = false
    @Environment(AppModel.self) private var model
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    @State private var loaded: (image: PlatformImage, data: Data, name: String)?
    @State private var failure: String?
    @State private var openFile = false

    static let maxInlineBytes = 16 * 1024 * 1024
    private var key: String { agent + "|" + (session ?? "") + "|" + src }
    private var isRemote: Bool { src.lowercased().hasPrefix("http://") || src.lowercased().hasPrefix("https://") }
    private var localPath: String? {
        if isRemote || src.lowercased().hasPrefix("data:") { return nil }
        return FileRef.path(fromURI: src) ?? (src.removingPercentEncoding ?? src)
    }

    var body: some View {
        // A lazy row scrolled back in starts with fresh @State: read the cache here, not only in .task, so its first
        // layout already has the image's height (not the 180 pt placeholder, or 0 for a quiet mention) and the
        // transcript above the viewport doesn't change height under the user's finger.
        let cache = InlineImageCache.shared
        Group {
            if let shown = loaded ?? cache.images[key] {
                ImageTile(image: shown.image, data: shown.data, name: shown.name, alt: alt, path: localPath)
            } else if quiet {
                Color.clear.frame(height: 0)
            } else if let failure = failure ?? cache.failed[key]?.reason {
                ImageFailureRow(title: alt.isEmpty ? (src as NSString).lastPathComponent : alt, reason: failure,
                                open: localPath == nil ? nil : { openFile = true },
                                retry: { Task { await load(force: true) } })
            } else {
                ImageLoadingBox().frame(maxWidth: 480).frame(height: 180)
            }
        }
        .task(id: key) { await load(force: false) }
        .sheet(isPresented: $openFile) { if let p = localPath { FileViewer(path: p, agent: agent, sessionId: session) } }
    }

    /// Shows the cached copy at once and refetches it when it is older than 30 s; a failure is never cached, so a
    /// path mentioned before the file existed shows up once it does (next appearance or Retry).
    private func load(force: Bool) async {
        let cache = InlineImageCache.shared
        if let c = cache.images[key], loaded?.data != c.data { loaded = c }
        if !force, cache.images[key] != nil, let at = cache.fetchedAt[key], Date().timeIntervalSince(at) < InlineImageCache.fresh { return }
        if !force, loaded == nil, let f = cache.failed[key], Date().timeIntervalSince(f.at) < InlineImageCache.fresh { failure = f.reason; return }
        failure = nil
        do {
            let (data, name) = try await fetch()
            cache.fetchedAt[key] = Date()
            cache.failed[key] = nil
            if cache.images[key]?.data == data { return }
            guard let ui = PlatformImage(data: data) else { throw BridgeError(code: -3, message: String(localized: "This image format can't be shown inline")) }
            let v = (image: ui, data: data, name: name)
            cache.images[key] = v
            loaded = v
        } catch {
            cache.failed[key] = (reason: error.localizedDescription, at: Date())
            if loaded == nil { failure = error.localizedDescription }
        }
    }

    private func fetch() async throws -> (Data, String) {
        let fallbackName = (src.split(separator: "?").first.map(String.init) ?? src).split(separator: "/").last.map(String.init) ?? "image"
        if isRemote, let url = URL(string: src) {
            let (data, resp) = try await URLSession.shared.data(from: url)
            if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
                throw BridgeError(code: h.statusCode, message: HTTPURLResponse.localizedString(forStatusCode: h.statusCode))
            }
            guard data.count <= Self.maxInlineBytes else { throw BridgeError(code: AppModel.fileTooLarge, message: String(localized: "Image is larger than 16 MB")) }
            return (data, fallbackName.removingPercentEncoding ?? fallbackName)
        }
        if src.lowercased().hasPrefix("data:"), let comma = src.firstIndex(of: ",") {
            let meta = src[..<comma], body = String(src[src.index(after: comma)...])
            guard let data = meta.contains(";base64") ? Data(base64Encoded: body) : body.removingPercentEncoding?.data(using: .utf8) else {
                throw BridgeError(code: -3, message: String(localized: "Invalid image data"))
            }
            return (data, "image")
        }
        guard let p = localPath else { throw BridgeError(code: -3, message: String(localized: "Unsupported image source")) }
        let f = try await model.fetchFile(p, agent: agent, sessionId: session, maxBytes: Self.maxInlineBytes)
        return (f.data, f.name)
    }
}

/// A decoded image in the transcript: never upscaled, capped at 480×320 (220×220 in a user bubble), tap for
/// QuickLook (zoom, share).
struct ImageTile: View {
    let image: PlatformImage
    let data: Data
    var name: String = "image.png"
    var alt: String = ""
    var path: String? = nil
    /// the original's size when `image` is a downscaled copy of `data`
    var pixelSize: CGSize? = nil
    var maxWidth: CGFloat = 480
    var maxHeight: CGFloat = 320
    var cornerRadius: CGFloat = Theme.Radius.row
    #if os(macOS)
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    #endif
    @State private var preview: URL?
    @State private var fileURL: URL?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ImageFit(pixelSize: pixelSize ?? image.tileSize, maxWidth: maxWidth, maxHeight: maxHeight) {
            Image(platformImage: image).resizable()
        }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.separatorLine, lineWidth: 0.5))
            .contentShape(shape)
            .onTapGesture { preview = localURL() }
            .contextMenu {
                Button { Platform.copy(image: original) } label: { Label("Copy", systemImage: "doc.on.doc") }
                ShareLink(item: Image(platformImage: original), preview: SharePreview(name, image: Image(platformImage: image))) {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
                #if os(iOS)
                Button { UIImageWriteToSavedPhotosAlbum(original, nil, nil, nil); Haptics.success() } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                #endif
                #if os(macOS)
                if let path { ShowInFinderButton(path: path, agent: agent, sessionId: session) }
                #endif
                if let path { Button { Platform.copy(path) } label: { Label("Copy Path", systemImage: "link") } }
            }
            .accessibilityElement()
            .accessibilityLabel(alt.isEmpty ? Text("Image") : Text(verbatim: alt))
            .accessibilityAddTraits([.isImage, .isButton])
            .accessibilityAction { preview = localURL() }
            .quickLookPreview($preview)
    }

    /// The full-size image, for what leaves the app.
    private var original: PlatformImage { pixelSize == nil ? image : PlatformImage(data: data) ?? image }

    /// QuickLook and the share sheet need a file; written once per tile.
    private func localURL() -> URL? {
        if let fileURL { return fileURL }
        let u = try? FetchedFile(path: name, data: data, mimeType: nil, binary: true).temporaryURL()
        fileURL = u
        return u
    }
}
