import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Leash

@MainActor
final class InlineImagePlaceholderTests: XCTestCase {

    // MARK: - ImageHeaderSize

    func testHeaderSizeParsesTruncatedPNGAndJPEGAndRejectsNonImages() {
        let wideData = Self.makeSamplePNG(width: 1200, height: 675, style: .wide)
        let tallData = Self.makeSamplePNG(width: 600, height: 1200, style: .tall)
        let squareData = Self.makeSamplePNG(width: 600, height: 600, style: .qr)

        XCTAssertEqual(ImageHeaderSize.pixelSize(from: wideData.prefix(64)), CGSize(width: 1200, height: 675))
        XCTAssertEqual(ImageHeaderSize.pixelSize(from: tallData.prefix(64)), CGSize(width: 600, height: 1200))
        XCTAssertEqual(ImageHeaderSize.pixelSize(from: squareData.prefix(64)), CGSize(width: 600, height: 600))

        let jpegData = Self.makeSampleJPEG(width: 800, height: 450)
        XCTAssertEqual(ImageHeaderSize.pixelSize(from: jpegData.prefix(4096)), CGSize(width: 800, height: 450))

        XCTAssertNil(ImageHeaderSize.pixelSize(from: Data("not an image file at all".utf8)))
        XCTAssertNil(ImageHeaderSize.pixelSize(from: Data([0x89, 0x50, 0x4E])))
    }

    // MARK: - Failure classification

    func testFailureDispositionSeparatesMissingAndNonImageFromConnectionErrors() {
        let missing = BridgeError(code: -32603, message: "ENOENT", problem: CallProblem(.fileNotFound))
        let notAFile = BridgeError(code: -32006, message: "not a file", problem: CallProblem(.notAFile))
        let outside = BridgeError(code: -32005, message: "outside", problem: CallProblem(.outsideHome))
        let unreadable = BridgeError(code: -32603, message: "EACCES", problem: CallProblem(.fileUnreadable))
        let tooLarge = BridgeError(code: AppModel.fileTooLarge, message: "too large", problem: CallProblem(.fileTooLarge))
        let badFormat = BridgeError(code: -3, message: "This image format can't be shown inline")
        let http404 = BridgeError(code: 404, message: "Not Found")

        for err in [missing, notAFile, outside, unreadable, tooLarge, badFormat, http404] {
            XCTAssertEqual(InlineImageFailureDisposition.classify(err), .hideQuietly, "Expected hideQuietly for \(err.message)")
        }

        XCTAssertEqual(InlineImageFailureDisposition.classify(BridgeError.notConnected), .retryable(.notConnected))
        XCTAssertEqual(InlineImageFailureDisposition.classify(URLError(.notConnectedToInternet)), .retryable(.notConnected))
        XCTAssertEqual(InlineImageFailureDisposition.classify(BridgeError.timeout), .retryable(.timedOut))
        XCTAssertEqual(InlineImageFailureDisposition.classify(BridgeError(code: -32001, message: "timed out", problem: CallProblem(.timedOut))), .retryable(.timedOut))
        XCTAssertEqual(InlineImageFailureDisposition.classify(URLError(.timedOut)), .retryable(.timedOut))

        let otherRetryable: [Error] = [
            BridgeError(code: -4, message: "no reply"),
            BridgeError(code: -32001, message: "stopping", problem: CallProblem(.bridgeStopping)),
            BridgeError(code: -32001, message: "not ready", problem: CallProblem(.agentNotReady)),
            BridgeError(code: -32004, message: "not attached", problem: CallProblem(.notAttached)),
            BridgeError(code: 503, message: "Service Unavailable"),
        ]
        for err in otherRetryable {
            XCTAssertEqual(InlineImageFailureDisposition.classify(err), .retryable(.failed), "Expected retryable(.failed) for \(err)")
        }

        // Verify chunk cap stays <= 256 KB so slow phone links stay responsive.
        XCTAssertEqual(AppModel.maxInlineImageChunkBytes, 256 * 1024)

        // Verify en and zh-Hans string catalog entries for retryable failure reasons.
        let bundle = Bundle(for: AppModel.self)
        func localized(_ key: String, lang: String) -> String {
            guard let path = bundle.path(forResource: lang, ofType: "lproj"), let lproj = Bundle(path: path) else {
                return bundle.localizedString(forKey: key, value: nil, table: nil)
            }
            return lproj.localizedString(forKey: key, value: nil, table: nil)
        }
        XCTAssertEqual(localized("image.failure.notConnected", lang: "en"), "Not connected")
        XCTAssertEqual(localized("image.failure.notConnected", lang: "zh-Hans"), "没连上 bridge")
        XCTAssertEqual(localized("image.failure.timedOut", lang: "en"), "Timed out")
        XCTAssertEqual(localized("image.failure.timedOut", lang: "zh-Hans"), "加载超时")
        XCTAssertEqual(localized("Couldn't load image", lang: "zh-Hans"), "图片加载失败")
    }

    // MARK: - Streaming guard

    func testStreamingHoldsBackHalfWrittenPathsAndEmitsCompletedOnes() {
        let userExample = "新二维码：/config/workspace/GameDesign/games/cliff-stop/verification/qr.png"

        // While streaming, bare path at the end of the tail block must not flash a placeholder yet.
        let streamingEnd = MarkdownView.parse(userExample, streaming: true)
        XCTAssertTrue(streamingEnd.allSatisfy { if case .mentionedImages = $0 { return false }; return true })

        // Trailing dot might become ".bak": still held back while streaming.
        let streamingDot = MarkdownView.parse(userExample + ".", streaming: true)
        XCTAssertTrue(streamingDot.allSatisfy { if case .mentionedImages = $0 { return false }; return true })

        // ".tif" at stream end might become ".tiff": held back while streaming.
        let streamingTif = MarkdownView.parse("见 /tmp/scan.tif", streaming: true)
        XCTAssertTrue(streamingTif.allSatisfy { if case .mentionedImages = $0 { return false }; return true })

        // Once followed by a delimiter (newline / punctuation / space), the path is complete even while streaming.
        let streamingComplete = MarkdownView.parse(userExample + "\n请扫码测试", streaming: true)
        let streamingMentions = streamingComplete.compactMap { if case .mentionedImages(let s) = $0 { return s }; return nil }
        XCTAssertEqual(streamingMentions, [["/config/workspace/GameDesign/games/cliff-stop/verification/qr.png"]])

        // Closed markdown link is complete immediately while streaming.
        let streamingLink = MarkdownView.parse("查看 [二维码](/tmp/qr.png)", streaming: true)
        let linkMentions = streamingLink.compactMap { if case .mentionedImages(let s) = $0 { return s }; return nil }
        XCTAssertEqual(linkMentions, [["/tmp/qr.png"]])

        // Once settled (streaming: false), the path at the end of the message emits immediately.
        let settled = MarkdownView.parse(userExample, streaming: false)
        let settledMentions = settled.compactMap { if case .mentionedImages(let s) = $0 { return s }; return nil }
        XCTAssertEqual(settledMentions, [["/config/workspace/GameDesign/games/cliff-stop/verification/qr.png"]])
    }

    func testStreamingPreservesEightImageLimitAndTappableFileLink() {
        let paths = (1...10).map { "/tmp/img\($0).png" }
        let md = paths.joined(separator: "\n\n")
        let blocks = MarkdownView.parse(md, streaming: false)
        let allMentions = blocks.compactMap { if case .mentionedImages(let s) = $0 { return s }; return nil }.flatMap { $0 }
        XCTAssertEqual(allMentions.count, 8)
        XCTAssertNotNil(MarkdownImages.fileLink("/config/workspace/GameDesign/games/cliff-stop/verification/qr.png"))
    }

    // MARK: - View states & Mac row height measurement

    func testMarkdownImageStatesMeasureExpectedHeightsForLoadingLoadedMissingAndFailed() {
        let model = AppModel()
        let cache = InlineImageCache.shared
        let session = "test-placeholder-\(UUID().uuidString)"
        let agent = "claude"

        func measure(_ view: some View, width: CGFloat = 361) -> CGSize {
            let wrapped = view
                .environment(model)
                .environment(\.embedAgent, agent)
                .environment(\.transcriptSession, session)
                .frame(width: width, alignment: .leading)
            let host = NSHostingController(rootView: AnyView(wrapped))
            return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        }

        // 1. Loading (unknown size): default skeleton height 180
        let loadingSrc = "/tmp/loading-unknown.png"
        let loadingSize = measure(MarkdownImage(src: loadingSrc, quiet: true))
        XCTAssertEqual(loadingSize.height, ImageLoadingBox.defaultHeight, accuracy: 2)

        // 2. Loading with known early header size (square 600x600 -> 320x320)
        let sizedSrc = "/tmp/loading-qr.png"
        cache.knownSizes["\(agent)|\(session)|\(sizedSrc)"] = CGSize(width: 600, height: 600)
        let sizedLoading = measure(MarkdownImage(src: sizedSrc, quiet: true))
        XCTAssertEqual(sizedLoading.height, 320, accuracy: 2)

        // 3. Loaded (square QR 600x600 -> 320x320)
        let loadedSrc = "/tmp/loaded-qr.png"
        let qrData = Self.makeSamplePNG(width: 600, height: 600, style: .qr)
        let qrImg = PlatformImage(data: qrData)!
        cache.images["\(agent)|\(session)|\(loadedSrc)"] = (image: qrImg, data: qrData, name: "qr.png")
        cache.fetchedAt["\(agent)|\(session)|\(loadedSrc)"] = Date()
        let loadedSize = measure(MarkdownImage(src: loadedSrc, quiet: true))
        XCTAssertEqual(loadedSize.height, 320, accuracy: 2)

        // 4. Missing file (quiet mention) -> collapses quietly to 0 height
        let missingSrc = "/tmp/missing.png"
        cache.failed["\(agent)|\(session)|\(missingSrc)"] = (reason: "No such file", disposition: .hideQuietly, at: Date())
        let missingSize = measure(MarkdownImage(src: missingSrc, quiet: true))
        XCTAssertEqual(missingSize.height, 0, accuracy: 0.5)

        // 5. Connection failed (quiet mention) -> keeps retryable tile footprint (non-zero)
        let failedSrc = "/tmp/offline.png"
        cache.failed["\(agent)|\(session)|\(failedSrc)"] = (reason: "Not connected to the bridge", disposition: .retryable(.notConnected), at: Date())
        let failedSize = measure(MarkdownImage(src: failedSrc, quiet: true))
        XCTAssertEqual(failedSize.height, ImageLoadingBox.defaultHeight, accuracy: 2)

        // Cleanup test cache keys
        for s in [loadingSrc, sizedSrc, loadedSrc, missingSrc, failedSrc] {
            let k = "\(agent)|\(session)|\(s)"
            cache.images[k] = nil
            cache.knownSizes[k] = nil
            cache.fetchedAt[k] = nil
            cache.failed[k] = nil
        }
    }

    // MARK: - Visual preview export (at iPhone width, light & dark)

    func testRenderImagePlaceholderPreviewsIfRequested() throws {
        let rawDir = ProcessInfo.processInfo.environment["LEASH_IMAGE_PREVIEW_DIR"]
            ?? (try? String(contentsOfFile: "/tmp/leash_image_preview_dir.txt", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        let outDir = rawDir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let outDir {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        }

        let wideData = Self.makeSamplePNG(width: 1200, height: 675, style: .wide)
        let tallData = Self.makeSamplePNG(width: 600, height: 1200, style: .tall)
        let qrData = Self.makeSamplePNG(width: 600, height: 600, style: .qr)
        let wideImg = PlatformImage(data: wideData)!
        let tallImg = PlatformImage(data: tallData)!
        let qrImg = PlatformImage(data: qrData)!

        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            let qrSheet = Self.renderPhoneView(
                PhoneQRChatSheet(qrImage: qrImg, qrData: qrData, dark: dark),
                width: 1620,
                height: 600,
                dark: dark
            )
            XCTAssertGreaterThan(qrSheet.width, 0)
            if let outDir {
                try Self.savePNG(qrSheet, to: outDir.appendingPathComponent("01-chat-qr-\(suffix).png"))
            }

            let shapesSheet = Self.renderPhoneView(
                PhoneShapesMatrixSheet(
                    wide: (wideImg, wideData, CGSize(width: 1200, height: 675)),
                    tall: (tallImg, tallData, CGSize(width: 600, height: 1200)),
                    qr: (qrImg, qrData, CGSize(width: 600, height: 600)),
                    dark: dark
                ),
                width: 1240,
                height: 1120,
                dark: dark
            )
            XCTAssertGreaterThan(shapesSheet.width, 0)
            if let outDir {
                try Self.savePNG(shapesSheet, to: outDir.appendingPathComponent("02-shapes-\(suffix).png"))
            }
        }
    }

    // MARK: - Preview helpers (iPhone 393 pt layout)

    private enum SampleStyle { case wide, tall, qr }

    private static func makeSamplePNG(width: Int, height: Int, style: SampleStyle) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        switch style {
        case .qr:
            ctx.setFillColor(CGColor(srgbRed: 0.985, green: 0.988, blue: 0.995, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cells = 25
            let margin = CGFloat(width) * 0.11
            let cell = (CGFloat(width) - margin * 2) / CGFloat(cells)
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.09, blue: 0.14, alpha: 1))
            func drawFinder(gx: Int, gy: Int) {
                for dy in 0..<7 {
                    for dx in 0..<7 {
                        let border = dx == 0 || dx == 6 || dy == 0 || dy == 6
                        let inner = dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4
                        if border || inner {
                            ctx.fill(CGRect(x: margin + CGFloat(gx + dx) * cell, y: margin + CGFloat(gy + dy) * cell, width: cell + 0.5, height: cell + 0.5))
                        }
                    }
                }
            }
            drawFinder(gx: 0, gy: 0)
            drawFinder(gx: cells - 7, gy: 0)
            drawFinder(gx: 0, gy: cells - 7)
            var seed: UInt64 = 0xC11F5709
            for gy in 0..<cells {
                for gx in 0..<cells {
                    let inTL = gx < 8 && gy < 8
                    let inTR = gx >= cells - 8 && gy < 8
                    let inBL = gx < 8 && gy >= cells - 8
                    if inTL || inTR || inBL { continue }
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    if (seed >> 33) % 2 == 0 {
                        ctx.fill(CGRect(x: margin + CGFloat(gx) * cell, y: margin + CGFloat(gy) * cell, width: cell + 0.5, height: cell + 0.5))
                    }
                }
            }
        case .wide:
            let colors = [
                CGColor(srgbRed: 0.12, green: 0.18, blue: 0.34, alpha: 1),
                CGColor(srgbRed: 0.16, green: 0.44, blue: 0.56, alpha: 1),
                CGColor(srgbRed: 0.88, green: 0.58, blue: 0.42, alpha: 1),
            ] as CFArray
            let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.55, 1])!
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.85))
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: 0))
            ctx.addLine(to: CGPoint(x: 0, y: CGFloat(height) * 0.36))
            ctx.addLine(to: CGPoint(x: CGFloat(width) * 0.34, y: CGFloat(height) * 0.52))
            ctx.addLine(to: CGPoint(x: CGFloat(width) * 0.62, y: CGFloat(height) * 0.30))
            ctx.addLine(to: CGPoint(x: CGFloat(width), y: CGFloat(height) * 0.44))
            ctx.addLine(to: CGPoint(x: CGFloat(width), y: 0))
            ctx.closePath()
            ctx.fillPath()
        case .tall:
            let colors = [
                CGColor(srgbRed: 0.16, green: 0.15, blue: 0.32, alpha: 1),
                CGColor(srgbRed: 0.30, green: 0.34, blue: 0.86, alpha: 1),
            ] as CFArray
            let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1])!
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: CGFloat(height)), options: [])
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16))
            for idx in 0..<5 {
                let y = CGFloat(height) * (0.14 + CGFloat(idx) * 0.16)
                let rect = CGRect(x: CGFloat(width) * 0.12, y: y, width: CGFloat(width) * 0.76, height: CGFloat(height) * 0.10)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 24, cornerHeight: 24, transform: nil))
                ctx.fillPath()
            }
        }
        let cg = ctx.makeImage()!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }

    private static func makeSampleJPEG(width: Int, height: Int) -> Data {
        let png = makeSamplePNG(width: width, height: height, style: .wide)
        let src = CGImageSourceCreateWithData(png as CFData, nil)!
        let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }

    private static func renderPhoneView<V: View>(_ view: V, width: CGFloat, height: CGFloat, dark: Bool) -> CGImage {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let framed = view
            .frame(width: width, height: height)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
        let hosting = NSHostingView(rootView: framed)
        hosting.appearance = appearance
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: height)
        hosting.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * scale),
            pixelsHigh: Int(height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
            hosting.displayIgnoringOpacity(hosting.bounds, in: NSGraphicsContext.current!)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private static func savePNG(_ image: CGImage, to url: URL) throws {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "InlineImagePlaceholderTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to write \(url.path)"])
        }
    }
}

/// Simulates an iPhone 393 pt chat viewport (16 pt horizontal padding, SpaceBackground, 12 pt image corner radius).
private struct PhoneChatFrame<Content: View>: View {
    let title: String
    let dark: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(dark ? Color(paletteHex: 0xA4AABF) : Color(paletteHex: 0x4B5263))
            ZStack(alignment: .topLeading) {
                SpaceBackground(stars: true)
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 393, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.separatorLine, lineWidth: 1))
        }
    }
}

private struct UserCaseProse: View {
    let dark: Bool
    var body: some View {
        var prefix = AttributedString("新二维码：")
        prefix.foregroundColor = Color(paletteHex: dark ? LeashPalette.textPrimary.dark : LeashPalette.textPrimary.light)
        var path = AttributedString("/config/workspace/GameDesign/games/cliff-stop/verification/qr.png")
        path.foregroundColor = Color(paletteHex: dark ? LeashPalette.accent.dark : LeashPalette.accent.light)
        return Text(prefix + path)
            .font(.system(size: 16))
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PhoneQRChatSheet: View {
    let qrImage: PlatformImage
    let qrData: Data
    let dark: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            PhoneChatFrame(title: "1. Skeleton (shimmer t = 0.42)", dark: dark) {
                UserCaseProse(dark: dark)
                ImageLoadingBox(fileName: "qr.png", cornerRadius: 12, fixedPhase: 0.42)
                    .frame(maxWidth: ImageLoadingBox.defaultMaxWidth)
                    .frame(height: ImageLoadingBox.defaultHeight)
            }
            PhoneChatFrame(title: "2. Skeleton (shimmer t = 0.58)", dark: dark) {
                UserCaseProse(dark: dark)
                ImageLoadingBox(fileName: "qr.png", cornerRadius: 12, fixedPhase: 0.58)
                    .frame(maxWidth: ImageLoadingBox.defaultMaxWidth)
                    .frame(height: ImageLoadingBox.defaultHeight)
            }
            PhoneChatFrame(title: "3. Loaded (600×600 QR)", dark: dark) {
                UserCaseProse(dark: dark)
                ImageTile(image: qrImage, data: qrData, name: "qr.png", cornerRadius: 12)
            }
            PhoneChatFrame(title: "4. Connection Failed (tap to retry)", dark: dark) {
                UserCaseProse(dark: dark)
                ImageFailureTile(fileName: "qr.png", reason: .notConnected, cornerRadius: 12, retry: {})
                    .frame(maxWidth: ImageLoadingBox.defaultMaxWidth)
                    .frame(height: ImageLoadingBox.defaultHeight)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(paletteHex: dark ? 0x05060A : 0xE7E9F2))
    }
}

private struct PhoneShapesMatrixSheet: View {
    let wide: (PlatformImage, Data, CGSize)
    let tall: (PlatformImage, Data, CGSize)
    let qr: (PlatformImage, Data, CGSize)
    let dark: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            PhoneChatFrame(title: "Loading (known header sizes)", dark: dark) {
                shapeLabel("Wide 1200×675 · screenshot.png")
                ImageFit(pixelSize: wide.2, maxWidth: 480, maxHeight: 320) {
                    ImageLoadingBox(fileName: "screenshot.png", cornerRadius: 12, fixedPhase: 0.44)
                }
                shapeLabel("Tall 600×1200 · mobile-flow.png")
                ImageFit(pixelSize: tall.2, maxWidth: 480, maxHeight: 320) {
                    ImageLoadingBox(fileName: "mobile-flow.png", cornerRadius: 12, fixedPhase: 0.56)
                }
                shapeLabel("Square 600×600 · qr.png")
                ImageFit(pixelSize: qr.2, maxWidth: 480, maxHeight: 320) {
                    ImageLoadingBox(fileName: "qr.png", cornerRadius: 12, fixedPhase: 0.38)
                }
            }
            PhoneChatFrame(title: "Loaded", dark: dark) {
                shapeLabel("Wide 1200×675 · screenshot.png")
                ImageTile(image: wide.0, data: wide.1, name: "screenshot.png", cornerRadius: 12)
                shapeLabel("Tall 600×1200 · mobile-flow.png")
                ImageTile(image: tall.0, data: tall.1, name: "mobile-flow.png", cornerRadius: 12)
                shapeLabel("Square 600×600 · qr.png")
                ImageTile(image: qr.0, data: qr.1, name: "qr.png", cornerRadius: 12)
            }
            PhoneChatFrame(title: "Connection Failed", dark: dark) {
                shapeLabel("Wide 1200×675 · screenshot.png")
                ImageFit(pixelSize: wide.2, maxWidth: 480, maxHeight: 320) {
                    ImageFailureTile(fileName: "screenshot.png", reason: .timedOut, cornerRadius: 12, retry: {})
                }
                shapeLabel("Tall 600×1200 · mobile-flow.png")
                ImageFit(pixelSize: tall.2, maxWidth: 480, maxHeight: 320) {
                    ImageFailureTile(fileName: "mobile-flow.png", reason: .notConnected, cornerRadius: 12, retry: {})
                }
                shapeLabel("Square 600×600 · qr.png")
                ImageFit(pixelSize: qr.2, maxWidth: 480, maxHeight: 320) {
                    ImageFailureTile(fileName: "qr.png", reason: .failed, cornerRadius: 12, retry: {})
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(paletteHex: dark ? 0x05060A : 0xE7E9F2))
    }

    private func shapeLabel(_ s: String) -> some View {
        Text(verbatim: s)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(paletteHex: dark ? LeashPalette.textSecondary.dark : LeashPalette.textSecondary.light))
    }
}
