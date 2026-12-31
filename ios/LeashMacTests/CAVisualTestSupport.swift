import AppKit
import Metal
import QuartzCore
import SwiftUI
import XCTest
@testable import Leash

/// Shared CARenderer -> Metal readback and labelled comparison-strip helpers for visual parity tests.
@MainActor
enum CAVisualHarness {
    static let darkBg = Color(red: 0.10, green: 0.11, blue: 0.15)
    static let lightBg = Color(red: 0.97, green: 0.97, blue: 0.98)

    struct RGBAImage {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]), Int(bytes[i + 3]))
        }

        func writePNG(to url: URL) throws {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .calibratedRGB, bytesPerRow: width * 4, bitsPerPixel: 32
            )!
            _ = bytes.withUnsafeBytes { src in
                memcpy(rep.bitmapData!, src.baseAddress!, bytes.count)
            }
            try rep.representation(using: .png, properties: [:])!.write(to: url)
        }
    }

    static var exportDir: URL? {
        guard let raw = (try? String(contentsOfFile: "/tmp/leash_ca_visual_dir.txt", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let url = URL(fileURLWithPath: raw, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func renderCARenderer<V: View>(
        _ view: V, size: CGSize, dark: Bool, scale: CGFloat = 2, settle: TimeInterval = 0.12,
        prepare: ((NSView, CALayer, CFTimeInterval) -> [CFTimeInterval])
    ) throws -> [RGBAImage] {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("Metal device unavailable")
        }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let window = FixedScaleWindow(
            contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false, fixedScale: scale
        )
        window.appearance = appearance
        let hosted = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.displayScale, scale)
            .environment(\.scenePhase, .active)
            .environment(\.isWindowVisible, true))
        hosted.appearance = appearance
        hosted.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosted
        window.orderFront(nil)
        hosted.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        hosted.layoutSubtreeIfNeeded()
        if let rootHostLayer = hosted.layer {
            applyContentsScale(scale, to: rootHostLayer)
        }
        window.displayIfNeeded()

        let baseTime = CACurrentMediaTime()
        let hostLayer = try XCTUnwrap(hosted.layer)
        let evalTimes = prepare(hosted, hostLayer, baseTime)

        window.contentView = nil
        window.orderOut(nil)
        hostLayer.removeFromSuperlayer()

        let pw = Int(size.width * scale), ph = Int(size.height * scale)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))

        let root = CALayer()
        root.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        root.anchorPoint = .zero
        root.position = .zero
        hostLayer.anchorPoint = .zero
        hostLayer.position = .zero
        hostLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        root.addSublayer(hostLayer)

        let renderer = CARenderer(mtlTexture: tex, options: [
            kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            kCARendererMetalCommandQueue: queue,
        ])
        renderer.layer = root
        renderer.bounds = CGRect(x: 0, y: 0, width: pw, height: ph)
        CATransaction.flush()

        var out: [RGBAImage] = []
        var bgra = [UInt8](repeating: 0, count: pw * ph * 4)
        for t in evalTimes {
            renderer.beginFrame(atTime: t, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            cb.commit()
            cb.waitUntilCompleted()

            tex.getBytes(&bgra, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
            var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
            for y in 0..<ph {
                let sy = ph - 1 - y
                for x in 0..<pw {
                    let si = (sy * pw + x) * 4
                    let di = (y * pw + x) * 4
                    rgba[di] = bgra[si + 2]
                    rgba[di + 1] = bgra[si + 1]
                    rgba[di + 2] = bgra[si]
                    rgba[di + 3] = bgra[si + 3]
                }
            }
            out.append(RGBAImage(width: pw, height: ph, bytes: rgba))
        }
        return out
    }

    static func renderReference<V: View>(_ view: V, size: CGSize, dark: Bool, scale: CGFloat = 2) throws -> RGBAImage {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var img: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let r = ImageRenderer(content: view.frame(width: size.width, height: size.height, alignment: .topLeading)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.isWindowVisible, true))
            r.scale = scale
            img = r.cgImage
        }
        let cg = try XCTUnwrap(img)
        let pw = cg.width, ph = cg.height
        var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pw, height: ph))
        return RGBAImage(width: pw, height: ph, bytes: rgba)
    }

    private static func applyContentsScale(_ scale: CGFloat, to layer: CALayer) {
        if layer.contentsScale != scale {
            layer.contentsScale = scale
            layer.setNeedsDisplay()
        }
        for sub in layer.sublayers ?? [] {
            applyContentsScale(scale, to: sub)
        }
    }

    /// Finds the first NSView of type `T` in a view subtree.
    static func findView<T: NSView>(in root: NSView, as type: T.Type = T.self) -> T? {
        if let hit = root as? T { return hit }
        for s in root.subviews {
            if let hit = findView(in: s, as: type) { return hit }
        }
        return nil
    }

    /// Finds the first animation matching `key` anywhere in a layer subtree.
    static func findAnimation(in layer: CALayer, key: String) -> CAAnimation? {
        if let a = layer.animation(forKey: key) { return a }
        for s in layer.sublayers ?? [] {
            if let a = findAnimation(in: s, key: key) { return a }
        }
        return nil
    }

    /// Computes weighted centroid and total diff energy against a background pixel (or baseline image) within `rect`.
    static func regionStats(img: RGBAImage, ref: RGBAImage, rect: CGRect, threshold: Int = 10)
        -> (count: Int, sum: Double, cx: Double, cy: Double, minY: Int, maxY: Int)
    {
        var count = 0, minY = img.height, maxY = -1
        var sum = 0.0, wx = 0.0, wy = 0.0
        let x0 = max(0, Int(rect.minX)), x1 = min(img.width, Int(rect.maxX))
        let y0 = max(0, Int(rect.minY)), y1 = min(img.height, Int(rect.maxY))
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = img.pixel(x, y), q = ref.pixel(x, y)
                let d = max(abs(p.r - q.r), max(abs(p.g - q.g), abs(p.b - q.b)))
                if d >= threshold {
                    count += 1
                    sum += Double(d)
                    wx += Double(x) * Double(d)
                    wy += Double(y) * Double(d)
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        return (count, sum, sum > 0 ? wx / sum : 0, sum > 0 ? wy / sum : 0, minY, maxY)
    }

    /// Composes a labelled vertical comparison image (e.g. original row above, new row below) and writes PNG.
    static func writeLabelledSheet(rows: [(label: String, frames: [RGBAImage])], dark: Bool, to url: URL) throws {
        guard let first = rows.first?.frames.first else { return }
        let fw = first.width, fh = first.height
        let cols = rows.map(\.frames.count).max() ?? 1
        let pad = 6
        let labelW = 220
        let w = labelW + cols * fw + (cols + 1) * pad
        let h = rows.count * fh + (rows.count + 1) * pad

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: w * 4, bitsPerPixel: 32
        )!
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext

        cg.setFillColor(dark ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.19, alpha: 1).cgColor
                             : NSColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 1).cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 16, weight: .semibold),
            .foregroundColor: dark ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.15, alpha: 1),
        ]

        for (r, row) in rows.enumerated() {
            let topY = pad + r * (fh + pad)
            let cgY = h - topY - fh
            let str = NSAttributedString(string: row.label, attributes: textAttrs)
            let strSize = str.size()
            str.draw(at: NSPoint(x: 10, y: CGFloat(cgY) + (CGFloat(fh) - strSize.height) * 0.5))

            for (c, img) in row.frames.enumerated() {
                let x0 = labelW + pad + c * (fw + pad)
                let src = Data(img.bytes)
                if let prov = CGDataProvider(data: src as CFData),
                   let frameCG = CGImage(
                    width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                   ) {
                    cg.draw(frameCG, in: CGRect(x: x0, y: cgY, width: img.width, height: img.height))
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

/// Borderless offscreen test window reporting a fixed backing scale so Core Animation / SwiftUI layers rasterize
/// at the harness's target scale regardless of the connected display's backing scale factor.
private final class FixedScaleWindow: NSWindow {
    private let fixedScale: CGFloat
    override var backingScaleFactor: CGFloat { fixedScale }

    init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool, fixedScale: CGFloat) {
        self.fixedScale = fixedScale
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }
}
