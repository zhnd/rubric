import CoreGraphics
import Foundation
import PDFKit

enum CoordinateMapper {
    nonisolated static func toTuple(_ rect: CGRect) -> [Double] {
        [
            Double(rect.origin.x),
            Double(rect.origin.y),
            Double(rect.size.width),
            Double(rect.size.height)
        ]
    }

    nonisolated static func fromTuple(_ tuple: [Double]) -> CGRect? {
        guard tuple.count == 4,
              tuple.allSatisfy({ $0.isFinite }),
              tuple[2] >= 0,
              tuple[3] >= 0 else {
            return nil
        }
        return CGRect(x: tuple[0], y: tuple[1], width: tuple[2], height: tuple[3])
    }

    nonisolated static func toTuples(_ rects: [CGRect]) -> [[Double]] {
        rects.map(toTuple)
    }

    nonisolated static func fromTuples(_ tuples: [[Double]]) -> [CGRect] {
        tuples.compactMap(fromTuple)
    }

    nonisolated static func unionRect(fromTuples tuples: [[Double]]) -> CGRect? {
        let rects = fromTuples(tuples)
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    nonisolated static func toOneBasedPage(_ zeroBasedIndex: Int, pageCount: Int) -> Int? {
        guard pageCount > 0, zeroBasedIndex >= 0, zeroBasedIndex < pageCount else {
            return nil
        }
        return zeroBasedIndex + 1
    }

    nonisolated static func toZeroBasedPageIndex(_ oneBasedPage: Int, pageCount: Int) -> Int? {
        guard pageCount > 0, oneBasedPage >= 1, oneBasedPage <= pageCount else {
            return nil
        }
        return oneBasedPage - 1
    }

    nonisolated static func clampOneBasedPage(_ page: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 1 }
        return min(max(page, 1), pageCount)
    }

    @MainActor
    static func convertToView(_ pageRect: CGRect, on page: PDFPage, in pdfView: PDFView) -> CGRect {
        pdfView.convert(pageRect, from: page)
    }

    @MainActor
    static func convertToPage(_ viewRect: CGRect, on page: PDFPage, in pdfView: PDFView) -> CGRect {
        pdfView.convert(viewRect, to: page)
    }

    @MainActor
    static func convertPointToPage(_ viewPoint: CGPoint, on page: PDFPage, in pdfView: PDFView) -> CGPoint {
        pdfView.convert(viewPoint, to: page)
    }

    /// Computes a SwiftUI top-left `.offset` origin for a floating overlay anchored to an AppKit (bottom-left) PDFView rect,
    /// ensuring the overlay avoids overlapping the anchor whenever vertical space permits.
    nonisolated static func overlayTopLeftOrigin(
        anchorRect: CGRect,
        containerSize: CGSize,
        overlaySize: CGSize,
        preferAbove: Bool,
        margin: CGFloat = 12,
        gap: CGFloat = 10
    ) -> CGPoint {
        let swiftUITopY = containerSize.height - anchorRect.maxY
        let swiftUIBottomY = containerSize.height - anchorRect.minY

        let rawX = anchorRect.midX - overlaySize.width * 0.5
        let maxX = max(containerSize.width - overlaySize.width - margin, margin)
        let clampedX = min(max(rawX, margin), maxX)

        let aboveTopY = swiftUITopY - overlaySize.height - gap
        let belowTopY = swiftUIBottomY + gap
        let aboveFits = aboveTopY >= margin
        let belowFits = (belowTopY + overlaySize.height) <= (containerSize.height - margin)

        let chosenY: CGFloat
        if preferAbove {
            if aboveFits {
                chosenY = aboveTopY
            } else if belowFits {
                chosenY = belowTopY
            } else {
                let spaceAbove = swiftUITopY - margin
                let spaceBelow = (containerSize.height - margin) - swiftUIBottomY
                chosenY = spaceAbove >= spaceBelow ? aboveTopY : belowTopY
            }
        } else {
            if belowFits {
                chosenY = belowTopY
            } else if aboveFits {
                chosenY = aboveTopY
            } else {
                let spaceAbove = swiftUITopY - margin
                let spaceBelow = (containerSize.height - margin) - swiftUIBottomY
                chosenY = spaceBelow >= spaceAbove ? belowTopY : aboveTopY
            }
        }

        let maxY = max(containerSize.height - overlaySize.height - margin, margin)
        let clampedY = min(max(chosenY, margin), maxY)
        return CGPoint(x: clampedX, y: clampedY)
    }
}
