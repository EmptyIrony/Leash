import CoreGraphics
import CoreText
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Rasterizes individual glyphs at `1/P` resolution with hard alpha thresholding (> 105 / 255)
/// for crisp, pixel-snapped Pixel Trail rendering and particle shedding.
enum StreamPixelGlyphs {
    struct Block: Equatable, Sendable {
        let col: Int
        let row: Int
    }

    final class Mask: NSObject, @unchecked Sendable {
        let cols: Int
        let rows: Int
        let ascentBlocks: CGFloat
        let blocks: [Block]

        init(cols: Int, rows: Int, ascentBlocks: CGFloat, blocks: [Block]) {
            self.cols = cols
            self.rows = rows
            self.ascentBlocks = ascentBlocks
            self.blocks = blocks
        }
    }

    private static let cache: NSCache<NSString, Mask> = {
        let c = NSCache<NSString, Mask>()
        c.countLimit = 512
        return c
    }()

    /// Returns cached solid block coordinates for `char` at font size `fontSize` and block size `blockPoints`.
    static func mask(for char: Character, fontSize: CGFloat, monospaced: Bool, blockPoints: CGFloat) -> Mask {
        let pKey = Int((blockPoints * 10).rounded())
        let fKey = Int((fontSize * 2).rounded())
        let key = "\(char)|\(fKey)|\(monospaced ? 1 : 0)|\(pKey)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let built = buildMask(for: char, fontSize: fontSize, monospaced: monospaced, blockPoints: max(0.5, blockPoints))
        cache.setObject(built, forKey: key)
        return built
    }

    private static func buildMask(for char: Character, fontSize: CGFloat, monospaced: Bool, blockPoints: CGFloat) -> Mask {
        let ctFont: CTFont
        #if os(iOS)
        let uiFont: UIFont = monospaced
            ? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            : .systemFont(ofSize: fontSize, weight: .regular)
        ctFont = uiFont as CTFont
        #else
        let nsFont: NSFont = monospaced
            ? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            : .systemFont(ofSize: fontSize, weight: .regular)
        ctFont = nsFont as CTFont
        #endif

        let ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let str = String(char)
        let attr = NSAttributedString(
            string: str,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1.0, alpha: 1.0),
            ]
        )
        let line = CTLineCreateWithAttributedString(attr)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let widthPt = max(fontSize * 0.4, advance)
        let heightPt = max(fontSize, ascent + descent)

        let cols = max(1, min(28, Int(ceil(widthPt / blockPoints)) + 1))
        let rows = max(1, min(28, Int(ceil(heightPt / blockPoints)) + 1))

        var bytes = [UInt8](repeating: 0, count: cols * rows)
        guard let ctx = CGContext(
            data: &bytes,
            width: cols,
            height: rows,
            bitsPerComponent: 8,
            bytesPerRow: cols,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else {
            return Mask(cols: cols, rows: rows, ascentBlocks: ascent / blockPoints, blocks: [])
        }

        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        // Scale down by 1/P so each pixel in this tiny context represents one solid pixel block.
        let invP = 1.0 / blockPoints
        ctx.scaleBy(x: invP, y: invP)
        // CoreGraphics origin is bottom-left: baseline sits at `descent` above bottom, so ascent sits above it.
        ctx.textPosition = CGPoint(x: 0, y: descent)
        CTLineDraw(line, ctx)

        var solid: [Block] = []
        solid.reserveCapacity((cols * rows) / 3)
        // Row 0 in memory is the top row of the bitmap (CoreGraphics flips memory top-down).
        for row in 0..<rows {
            let rowOffset = row * cols
            for col in 0..<cols {
                if bytes[rowOffset + col] > 105 {
                    solid.append(Block(col: col, row: row))
                }
            }
        }
        return Mask(cols: cols, rows: rows, ascentBlocks: ascent / blockPoints, blocks: solid)
    }
}
