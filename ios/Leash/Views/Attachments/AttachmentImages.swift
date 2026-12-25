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
    @State private var failure: (reason: String, retryReason: InlineImageRetryReason?)?
    @State private var attempt = 0

    var body: some View {
        // read the cache here too: a lazy row scrolled back in shows the image in its first layout
        let shown = loaded ?? RemoteImageLoader.shared.cached(image.ref)
        let size = image.pixelSize ?? RemoteImageLoader.shared.knownSize(image.ref)
        // a ZStack, not a Group: the task must outlive the switch between placeholder, failure and tile
        ZStack(alignment: .topLeading) {
            if let shown {
                ImageTile(image: shown.thumbnail, data: shown.data, name: name, pixelSize: shown.pixelSize,
                          maxWidth: maxWidth, maxHeight: maxHeight, cornerRadius: cornerRadius)
                    .transition(.opacity)
            } else if let failure {
                if let retryReason = failure.retryReason {
                    sizedBox(size) {
                        ImageFailureTile(fileName: name, reason: retryReason, cornerRadius: cornerRadius, retry: { attempt += 1 })
                    }
                    .transition(.opacity)
                } else {
                    // over the placeholder's footprint, so failing and retrying don't move the transcript
                    placeholder(size).hidden()
                    ImageFailureRow(title: String(localized: "Image"), reason: failure.reason, retry: { attempt += 1 })
                        .transition(.opacity)
                }
            } else {
                placeholder(size)
                    .transition(.opacity)
            }
        }
        .task(id: attempt) { await load() }
        // a failure from a dropped link, or from a bridge that restarted and had not loaded the conversation again
        .onChange(of: model.isConnected) { _, connected in if connected && failure != nil { attempt += 1 } }
        .onChange(of: model.attachCount) { _, _ in if failure != nil { attempt += 1 } }
    }

    @ViewBuilder private func placeholder(_ size: CGSize?) -> some View {
        sizedBox(size) {
            ImageLoadingBox(fileName: name, cornerRadius: cornerRadius)
        }
    }

    @ViewBuilder private func sizedBox<Content: View>(_ size: CGSize?, @ViewBuilder content: () -> Content) -> some View {
        if let size {
            ImageFit(pixelSize: size, maxWidth: maxWidth, maxHeight: maxHeight) { content() }
        } else {
            content()
                .frame(maxWidth: min(maxWidth, ImageLoadingBox.defaultMaxWidth))
                .frame(height: min(maxHeight, ImageLoadingBox.defaultHeight))
        }
    }

    /// Runs on every appearance, so a failed image is asked for again when it comes back on screen.
    private func load() async {
        if let c = RemoteImageLoader.shared.cached(image.ref) { loaded = c; return }
        guard loaded == nil, let session else { return }
        failure = nil
        do {
            let result = try await RemoteImageLoader.shared.image(image.ref, sessionId: session, agent: agent, link: model.link)
            withAnimation(Motion.quick) { loaded = result }
        } catch {
            if !Task.isCancelled && !(error is CancellationError) {
                let retryReason = InlineImageFailureDisposition.classify(error).retryReason
                withAnimation(Motion.quick) { failure = (error.localizedDescription, retryReason) }
            }
        }
    }
}

// MARK: - Inline images

/// Loaded inline images per agent|conversation|src, so a lazy transcript doesn't refetch or jump while scrolling.
@MainActor
final class InlineImageCache {
    static let shared = InlineImageCache()
    var images: [String: (image: PlatformImage, data: Data, name: String)] = [:]
    /// pixel dimensions known from an early header chunk or prior load
    var knownSizes: [String: CGSize] = [:]
    /// when each key was last fetched: agents rewrite the same file (screenshot.png), so a copy older than this is refetched
    var fetchedAt: [String: Date] = [:]
    /// recent failures (reason, disposition, when), so scrolling past a path that doesn't exist doesn't refetch every time
    var failed: [String: (reason: String, disposition: InlineImageFailureDisposition, at: Date)] = [:]
    static let fresh: TimeInterval = 30
}

/// An image from a markdown answer: `![alt](src)` (remote, data:, or a path on the agent's host), or a path the
/// agent mentions (`quiet`: shows a skeleton while loading, hides quietly if missing or not an image, and keeps a
/// retryable tile when the connection failed).
struct MarkdownImage: View {
    let src: String
    var alt: String = ""
    var quiet = false
    @Environment(AppModel.self) private var model
    @Environment(\.embedAgent) private var agent
    @Environment(\.transcriptSession) private var session
    @State private var loaded: (image: PlatformImage, data: Data, name: String)?
    @State private var knownSize: CGSize?
    @State private var failure: (reason: String, disposition: InlineImageFailureDisposition)?
    @State private var attempt = 0
    @State private var openFile = false

    static let maxInlineBytes = 16 * 1024 * 1024
    static let maxWidth: CGFloat = 480
    static let maxHeight: CGFloat = 320
    private var key: String { agent + "|" + (session ?? "") + "|" + src }
    private var isRemote: Bool { src.lowercased().hasPrefix("http://") || src.lowercased().hasPrefix("https://") }
    private var localPath: String? {
        if isRemote || src.lowercased().hasPrefix("data:") { return nil }
        return FileRef.path(fromURI: src) ?? (src.removingPercentEncoding ?? src)
    }
    private var displayName: String {
        if !alt.isEmpty { return alt }
        let base = src.split(separator: "?").first.map(String.init) ?? src
        let last = (base as NSString).lastPathComponent
        let decoded = last.removingPercentEncoding ?? last
        return decoded.isEmpty ? String(localized: "Image") : decoded
    }

    var body: some View {
        // Read the cache synchronously so a lazy row scrolled back in lays out at the exact image (or hidden) height
        // on frame 0 without flashing a skeleton or shifting the transcript.
        let cache = InlineImageCache.shared
        let shown = loaded ?? cache.images[key]
        let size = knownSize ?? cache.knownSizes[key]
        let cachedFailure = cache.failed[key].flatMap { Date().timeIntervalSince($0.at) < InlineImageCache.fresh ? $0 : nil }
        let currentFailure = failure ?? cachedFailure.map { ($0.reason, $0.disposition) }

        ZStack(alignment: .topLeading) {
            if let shown {
                ImageTile(image: shown.image, data: shown.data, name: shown.name, alt: alt, path: localPath)
                    .transition(.opacity)
            } else if let currentFailure {
                if let retryReason = currentFailure.disposition.retryReason {
                    sizedBox(size) {
                        ImageFailureTile(fileName: displayName, reason: retryReason, retry: retry)
                    }
                    .transition(.opacity)
                } else if quiet {
                    Color.clear.frame(width: 0, height: 0)
                } else {
                    ImageFailureRow(title: displayName, reason: currentFailure.reason,
                                    open: localPath == nil ? nil : { openFile = true },
                                    retry: retry)
                        .transition(.opacity)
                }
            } else {
                sizedBox(size) {
                    ImageLoadingBox(fileName: displayName)
                }
                .transition(.opacity)
            }
        }
        .task(id: "\(key)#\(attempt)") { await load(force: attempt > 0) }
        .onChange(of: model.isConnected) { _, connected in
            if connected, (failure?.disposition ?? cachedFailure?.disposition)?.retryReason != nil { retry() }
        }
        .onChange(of: model.attachCount) { _, _ in
            if (failure?.disposition ?? cachedFailure?.disposition)?.retryReason != nil { retry() }
        }
        .sheet(isPresented: $openFile) { if let p = localPath { FileViewer(path: p, agent: agent, sessionId: session) } }
    }

    @ViewBuilder private func sizedBox<Content: View>(_ size: CGSize?, @ViewBuilder content: () -> Content) -> some View {
        if let size {
            ImageFit(pixelSize: size, maxWidth: Self.maxWidth, maxHeight: Self.maxHeight) { content() }
        } else {
            content()
                .frame(maxWidth: ImageLoadingBox.defaultMaxWidth)
                .frame(height: ImageLoadingBox.defaultHeight)
        }
    }

    private func retry() {
        let cache = InlineImageCache.shared
        cache.failed[key] = nil
        withAnimation(Motion.quick) { failure = nil }
        attempt += 1
    }

    /// Shows the cached copy at once and refetches when older than 30 s; missing/non-image failures are remembered for
    /// 30 s so scrolling doesn't re-probe them, while connection failures retry on reconnect or tap.
    private func load(force: Bool) async {
        let cache = InlineImageCache.shared
        if let c = cache.images[key], loaded?.data != c.data { loaded = c }
        if !force, cache.images[key] != nil, let at = cache.fetchedAt[key], Date().timeIntervalSince(at) < InlineImageCache.fresh { return }
        if !force, loaded == nil, let f = cache.failed[key], Date().timeIntervalSince(f.at) < InlineImageCache.fresh {
            if f.disposition == .hideQuietly || !model.isConnected {
                failure = (f.reason, f.disposition)
                return
            }
        }
        if !force, cache.images[key] == nil {
            // Brief settle delay so rows flung past quickly cancel before hitting the bridge.
            try? await Task.sleep(for: .milliseconds(60))
            if Task.isCancelled { return }
        }
        failure = nil
        do {
            let (data, name) = try await fetch()
            if Task.isCancelled { return }
            cache.fetchedAt[key] = Date()
            cache.failed[key] = nil
            if cache.images[key]?.data == data { return }
            guard let ui = PlatformImage(data: data) else {
                throw BridgeError(code: -3, message: String(localized: "This image format can't be shown inline"))
            }
            let v = (image: ui, data: data, name: name)
            cache.images[key] = v
            cache.knownSizes[key] = ui.tileSize
            withAnimation(knownSize == nil ? Motion.layout : Motion.quick) {
                knownSize = ui.tileSize
                loaded = v
            }
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            let disposition = InlineImageFailureDisposition.classify(error)
            let reason = error.localizedDescription
            cache.failed[key] = (reason: reason, disposition: disposition, at: Date())
            if loaded == nil {
                withAnimation(disposition == .hideQuietly && quiet ? Motion.layout : Motion.quick) {
                    failure = (reason, disposition)
                }
            }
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
        let cacheKey = key
        let f = try await model.fetchImageFile(p, agent: agent, sessionId: session, maxBytes: Self.maxInlineBytes) { sz in
            InlineImageCache.shared.knownSizes[cacheKey] = sz
            withAnimation(Motion.layout) { knownSize = sz }
        }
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
