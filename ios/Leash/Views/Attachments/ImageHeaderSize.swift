import Foundation
import ImageIO
import SwiftUI

/// Reads image pixel dimensions from partial or complete bytes without decoding pixels.
/// Uses a fast byte-level header parser for PNG/GIF/WebP/BMP/JPEG (works from the first 24–64 bytes even before
/// `CGImageSourceCreateIncremental` has enough compressed payload) and falls back to ImageIO for HEIC/TIFF.
enum ImageHeaderSize {
    /// Returns the displayed pixel size (honouring EXIF 90°/270° rotations) once enough header bytes have arrived.
    static func pixelSize(from data: Data) -> CGSize? {
        guard data.count >= 10 else { return nil }
        if let fast = parseFast(data) { return fast }
        guard data.count >= 16 else { return nil }
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, data as CFData, false)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private static func parseFast(_ data: Data) -> CGSize? {
        data.withUnsafeBytes { raw -> CGSize? in
            guard let b = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let n = raw.count
            return parsePNG(b, n) ?? parseGIF(b, n) ?? parseWebP(b, n) ?? parseBMP(b, n) ?? parseJPEG(b, n)
        }
    }

    private static func valid(_ w: Int, _ h: Int) -> CGSize? {
        (1...65536).contains(w) && (1...65536).contains(h) ? CGSize(width: w, height: h) : nil
    }

    private static func u16be(_ b: UnsafePointer<UInt8>, _ i: Int) -> Int { (Int(b[i]) << 8) | Int(b[i + 1]) }
    private static func u16le(_ b: UnsafePointer<UInt8>, _ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
    private static func u24le(_ b: UnsafePointer<UInt8>, _ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) | (Int(b[i + 2]) << 16) }
    private static func u32be(_ b: UnsafePointer<UInt8>, _ i: Int) -> Int {
        (Int(b[i]) << 24) | (Int(b[i + 1]) << 16) | (Int(b[i + 2]) << 8) | Int(b[i + 3])
    }
    private static func s32le(_ b: UnsafePointer<UInt8>, _ i: Int) -> Int {
        Int(Int32(bitPattern: UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)))
    }

    private static func parsePNG(_ b: UnsafePointer<UInt8>, _ n: Int) -> CGSize? {
        guard n >= 24,
              b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
              b[4] == 0x0D, b[5] == 0x0A, b[6] == 0x1A, b[7] == 0x0A,
              b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 else { return nil }
        return valid(u32be(b, 16), u32be(b, 20))
    }

    private static func parseGIF(_ b: UnsafePointer<UInt8>, _ n: Int) -> CGSize? {
        guard n >= 10, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38,
              (b[4] == 0x37 || b[4] == 0x39), b[5] == 0x61 else { return nil }
        return valid(u16le(b, 6), u16le(b, 8))
    }

    private static func parseBMP(_ b: UnsafePointer<UInt8>, _ n: Int) -> CGSize? {
        guard n >= 26, b[0] == 0x42, b[1] == 0x4D, s32le(b, 14) >= 40 else { return nil }
        return valid(s32le(b, 18), abs(s32le(b, 22)))
    }

    private static func parseWebP(_ b: UnsafePointer<UInt8>, _ n: Int) -> CGSize? {
        guard n >= 30,
              b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
              b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 else { return nil }
        if b[12] == 0x56, b[13] == 0x50, b[14] == 0x38, b[15] == 0x58 { // VP8X
            return valid(u24le(b, 24) + 1, u24le(b, 27) + 1)
        }
        if b[12] == 0x56, b[13] == 0x50, b[14] == 0x38, b[15] == 0x20, // VP8
           b[23] == 0x9D, b[24] == 0x01, b[25] == 0x2A {
            return valid(u16le(b, 26) & 0x3FFF, u16le(b, 28) & 0x3FFF)
        }
        if b[12] == 0x56, b[13] == 0x50, b[14] == 0x38, b[15] == 0x4C, b[20] == 0x2F { // VP8L
            let bits = UInt32(b[21]) | (UInt32(b[22]) << 8) | (UInt32(b[23]) << 16) | (UInt32(b[24]) << 24)
            return valid(Int(bits & 0x3FFF) + 1, Int((bits >> 14) & 0x3FFF) + 1)
        }
        return nil
    }

    private static func parseJPEG(_ b: UnsafePointer<UInt8>, _ n: Int) -> CGSize? {
        guard n >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var pos = 2
        var swapAxes = false
        while pos + 1 < n {
            guard b[pos] == 0xFF else { return nil }
            while pos < n && b[pos] == 0xFF { pos += 1 }
            guard pos < n else { return nil }
            let marker = b[pos]
            pos += 1
            if marker == 0xD9 || marker == 0xDA { return nil }
            if marker == 0x01 || (0xD0...0xD8).contains(marker) { continue }
            guard pos + 2 <= n else { return nil }
            let segLen = u16be(b, pos)
            let isSOF = (0xC0...0xC3).contains(marker) || (0xC5...0xC7).contains(marker)
                || (0xC9...0xCB).contains(marker) || (0xCD...0xCF).contains(marker)
            if segLen < 2 || pos + segLen > n {
                if isSOF && pos + 7 <= n {
                    let h = u16be(b, pos + 3), w = u16be(b, pos + 5)
                    return swapAxes ? valid(h, w) : valid(w, h)
                }
                return nil
            }
            if marker == 0xE1 && segLen >= 16 {
                let orient = parseExifOrientation(b, start: pos + 2, len: segLen - 2, limit: n)
                if (5...8).contains(orient) { swapAxes = true }
            } else if isSOF && segLen >= 7 {
                let h = u16be(b, pos + 3), w = u16be(b, pos + 5)
                return swapAxes ? valid(h, w) : valid(w, h)
            }
            pos += segLen
        }
        return nil
    }

    private static func parseExifOrientation(_ b: UnsafePointer<UInt8>, start: Int, len: Int, limit: Int) -> Int {
        let end = min(start + len, limit)
        guard end - start >= 14,
              b[start] == 0x45, b[start + 1] == 0x78, b[start + 2] == 0x69, b[start + 3] == 0x66,
              b[start + 4] == 0, b[start + 5] == 0 else { return 1 }
        let tiff = start + 6
        let little: Bool
        if b[tiff] == 0x49 && b[tiff + 1] == 0x49 { little = true }
        else if b[tiff] == 0x4D && b[tiff + 1] == 0x4D { little = false }
        else { return 1 }
        let ifdOffset = little ? s32le(b, tiff + 4) : u32be(b, tiff + 4)
        guard ifdOffset >= 8, tiff + ifdOffset + 2 <= end else { return 1 }
        let dir = tiff + ifdOffset
        let count = little ? u16le(b, dir) : u16be(b, dir)
        var entry = dir + 2
        for _ in 0..<count {
            guard entry + 12 <= end else { break }
            let tag = little ? u16le(b, entry) : u16be(b, entry)
            if tag == 0x0112 {
                return little ? u16le(b, entry + 8) : u16be(b, entry + 8)
            }
            entry += 12
        }
        return 1
    }
}

/// Localized reason shown on a retryable image failure tile (never raw English `BridgeError.message`).
enum InlineImageRetryReason: Equatable, Sendable {
    case notConnected
    case timedOut
    case failed

    var localizedText: String {
        switch self {
        case .notConnected: String(localized: "image.failure.notConnected", defaultValue: "Not connected")
        case .timedOut: String(localized: "image.failure.timedOut", defaultValue: "Timed out")
        case .failed: String(localized: "Couldn't load image")
        }
    }

    var localizedKey: LocalizedStringKey {
        switch self {
        case .notConnected: "image.failure.notConnected"
        case .timedOut: "image.failure.timedOut"
        case .failed: "Couldn't load image"
        }
    }
}

/// How an inline or mentioned image responds to a fetch/decode failure.
enum InlineImageFailureDisposition: Equatable, Sendable {
    /// The file does not exist, is outside home, is too large, or is not an image: collapse quietly for mentions.
    case hideQuietly
    /// The bridge link, host, or network failed: keep the tile and retry on tap or reconnect.
    case retryable(InlineImageRetryReason)

    var retryReason: InlineImageRetryReason? {
        if case .retryable(let reason) = self { return reason }
        return nil
    }

    /// Classifies an error from `fetchImageFile`, `URLSession`, or image decoding.
    static func classify(_ error: Error) -> InlineImageFailureDisposition {
        if let bridge = error as? BridgeError {
            if let kind = bridge.problem?.kind {
                switch kind {
                case .fileNotFound, .notAFile, .outsideHome, .fileUnreadable, .fileTooLarge, .unsupported, .unknownAgent:
                    return .hideQuietly
                case .timedOut:
                    return .retryable(.timedOut)
                case .bridgeStopping, .agentNotReady, .agentRestarted, .agentExited, .notAttached, .reattach, .unknownSession:
                    return .retryable(.failed)
                default:
                    return .hideQuietly
                }
            }
            switch bridge.code {
            case -1:
                return .retryable(.notConnected)
            case -2:
                return .retryable(.timedOut)
            case -4:
                return .retryable(.failed)
            case -32005, -32006, AppModel.fileTooLarge:
                return .hideQuietly
            case 400..<500:
                return .hideQuietly
            case 500..<600:
                return .retryable(.failed)
            default:
                return .hideQuietly
            }
        }
        if let urlError = error as? URLError {
            return .retryable(classifyURLErrorCode(urlError.code.rawValue))
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return .retryable(classifyURLErrorCode(ns.code))
        }
        return .hideQuietly
    }

    private static func classifyURLErrorCode(_ code: Int) -> InlineImageRetryReason {
        switch code {
        case NSURLErrorTimedOut:
            return .timedOut
        case NSURLErrorNotConnectedToInternet,
             NSURLErrorNetworkConnectionLost,
             NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorDataNotAllowed:
            return .notConnected
        default:
            return .failed
        }
    }
}

extension AppModel {
    static let maxInlineImageChunkBytes = 256 * 1024

    /// Fetches a host image via `bridge/readFileChunk`, reading a small first chunk (64 KB) so pixel dimensions can be
    /// reported before large images finish downloading, and at most 256 KB per subsequent chunk so slow phone links
    /// stay responsive. Stops cleanly between chunks if the view disappears or its task is cancelled.
    func fetchImageFile(
        _ path: String,
        agent: String,
        sessionId: String?,
        maxBytes: Int = MarkdownImage.maxInlineBytes,
        firstChunkBytes: Int = 64 * 1024,
        chunkBytes: Int = AppModel.maxInlineImageChunkBytes,
        onPixelSize: @escaping @MainActor (CGSize) -> Void = { _ in }
    ) async throws -> FetchedFile {
        let cappedFirst = max(1, min(firstChunkBytes, Self.maxInlineImageChunkBytes))
        let cappedChunk = max(1, min(chunkBytes, Self.maxInlineImageChunkBytes))
        var offset = 0
        var resolvedPath = path
        var mimeType: String?
        var binary = true
        var totalSize = 0
        var buffer = Data()
        var reportedSize = false

        while true {
            try Task.checkCancellation()
            let requestLength = offset == 0 ? min(cappedFirst, maxBytes) : min(cappedChunk, max(1, maxBytes - offset))
            let params = ReadFileChunkParams(path: path, sessionId: sessionId, offset: offset, length: requestLength, agent: agent)
            let chunk = try FileChunk(result: try await link.call("bridge/readFileChunk", JSON(encoding: params), timeout: 120))
            try Task.checkCancellation()
            if offset == 0 {
                resolvedPath = chunk.path
                totalSize = chunk.size
                mimeType = chunk.mimeType
                binary = chunk.binary
                if totalSize > maxBytes {
                    let mb = max(1, Int((Double(maxBytes) / 1_048_576.0).rounded()))
                    let problem = CallProblem(
                        kind: .fileTooLarge, agent: nil, agentProblem: nil, holder: nil, feature: nil, rewind: nil,
                        size: totalSize, limit: maxBytes, path: resolvedPath, io: nil, command: nil
                    )
                    throw BridgeError(code: AppModel.fileTooLarge, message: "file too large (limit \(mb) MB)", problem: problem)
                }
                if totalSize > 0 { buffer.reserveCapacity(totalSize) }
            }
            let bytes = try decodeBase64(chunk.data, what: "bridge/readFileChunk result")
            try Task.checkCancellation()
            if !bytes.isEmpty {
                buffer.append(bytes)
                offset += bytes.count
                if buffer.count > maxBytes {
                    let mb = max(1, Int((Double(maxBytes) / 1_048_576.0).rounded()))
                    let problem = CallProblem(
                        kind: .fileTooLarge, agent: nil, agentProblem: nil, holder: nil, feature: nil, rewind: nil,
                        size: buffer.count, limit: maxBytes, path: resolvedPath, io: nil, command: nil
                    )
                    throw BridgeError(code: AppModel.fileTooLarge, message: "file too large (limit \(mb) MB)", problem: problem)
                }
            }
            if !reportedSize && !chunk.eof, let pixelSize = ImageHeaderSize.pixelSize(from: buffer) {
                reportedSize = true
                onPixelSize(pixelSize)
            }
            if chunk.eof || bytes.isEmpty || (totalSize > 0 && offset >= totalSize) { break }
        }
        return FetchedFile(path: resolvedPath, data: buffer, mimeType: mimeType, binary: binary)
    }
}
