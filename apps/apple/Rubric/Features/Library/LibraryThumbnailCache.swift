import AppKit
import PDFKit

/// Asynchronous, thread-safe PDF first-page cover thumbnail renderer & in-memory cache.
final class LibraryThumbnailCache: @unchecked Sendable {
    static let shared = LibraryThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 120
    }

    func cachedThumbnail(cacheKey: String) -> NSImage? {
        cache.object(forKey: cacheKey as NSString)
    }

    func thumbnail(
        for fileURL: URL,
        cacheKey: String,
        targetPixelSize: CGSize = CGSize(width: 360, height: 486)
    ) async -> NSImage? {
        if let existing = cache.object(forKey: cacheKey as NSString) {
            return existing
        }

        let rendered: NSImage? = await Task.detached(priority: .userInitiated) {
            Self.renderFirstPageCover(at: fileURL, targetPixelSize: targetPixelSize)
        }.value

        if let rendered {
            cache.setObject(rendered, forKey: cacheKey as NSString)
        }
        return rendered
    }

    func invalidate(cacheKey: String) {
        cache.removeObject(forKey: cacheKey as NSString)
    }

    private static func renderFirstPageCover(at url: URL, targetPixelSize: CGSize) -> NSImage? {
        guard FileManager.default.fileExists(atPath: url.path),
              let pdfDoc = PDFDocument(url: url),
              let firstPage = pdfDoc.page(at: 0) else {
            return nil
        }

        let cropBox = firstPage.bounds(for: .cropBox)
        guard cropBox.width > 1, cropBox.height > 1 else { return nil }

        // Render on a clean white paper background so transparent PDFs stay crisp in both Light and Dark Mode.
        let scale = min(targetPixelSize.width / cropBox.width, targetPixelSize.height / cropBox.height)
        let pixelWidth = max(1, Int((cropBox.width * scale).rounded()))
        let pixelHeight = max(1, Int((cropBox.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return firstPage.thumbnail(of: targetPixelSize, for: .cropBox)
        }

        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        ctx.interpolationQuality = .high
        ctx.saveGState()
        let transform = firstPage.transform(for: .cropBox)
        ctx.scaleBy(x: CGFloat(pixelWidth) / cropBox.width, y: CGFloat(pixelHeight) / cropBox.height)
        ctx.concatenate(transform)
        firstPage.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            return firstPage.thumbnail(of: targetPixelSize, for: .cropBox)
        }

        let pointSize = NSSize(width: CGFloat(pixelWidth) / 2.0, height: CGFloat(pixelHeight) / 2.0)
        return NSImage(cgImage: cgImage, size: pointSize)
    }
}
