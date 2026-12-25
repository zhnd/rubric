import AppKit
import CoreGraphics
import PDFKit
import XCTest
@testable import Rubric

final class CoordinateMapperTests: XCTestCase {
    @MainActor
    func testPDFPageAndViewSpaceRoundTrip() throws {
        let pdfData = makeBlankPDFData(pageCount: 1, pageSize: CGSize(width: 612, height: 792))
        let document = try XCTUnwrap(PDFDocument(data: pdfData))
        let page = try XCTUnwrap(document.page(at: 0))

        let pdfView = PDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 1000))
        pdfView.document = document
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.5
        pdfView.layoutSubtreeIfNeeded()

        let originalPageRect = CGRect(x: 72, y: 540, width: 220, height: 36)
        let viewRect = CoordinateMapper.convertToView(originalPageRect, on: page, in: pdfView)
        let roundTrippedPageRect = CoordinateMapper.convertToPage(viewRect, on: page, in: pdfView)

        XCTAssertEqual(roundTrippedPageRect.origin.x, originalPageRect.origin.x, accuracy: 0.01)
        XCTAssertEqual(roundTrippedPageRect.origin.y, originalPageRect.origin.y, accuracy: 0.01)
        XCTAssertEqual(roundTrippedPageRect.size.width, originalPageRect.size.width, accuracy: 0.01)
        XCTAssertEqual(roundTrippedPageRect.size.height, originalPageRect.size.height, accuracy: 0.01)

        let viewPoint = CGPoint(x: viewRect.midX, y: viewRect.midY)
        let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: pdfView)
        XCTAssertEqual(pagePoint.x, originalPageRect.midX, accuracy: 0.01)
        XCTAssertEqual(pagePoint.y, originalPageRect.midY, accuracy: 0.01)
    }

    func testTupleSerializationAndDeserialization() {
        let rect = CGRect(x: 12.5, y: 34.25, width: 100.0, height: 18.5)
        let tuple = CoordinateMapper.toTuple(rect)
        XCTAssertEqual(tuple, [12.5, 34.25, 100.0, 18.5])
        XCTAssertEqual(CoordinateMapper.fromTuple(tuple), rect)

        // Invalid tuples
        XCTAssertNil(CoordinateMapper.fromTuple([1, 2, 3]))
        XCTAssertNil(CoordinateMapper.fromTuple([1, 2, 3, 4, 5]))
        XCTAssertNil(CoordinateMapper.fromTuple([1, 2, -10, 5]))
        XCTAssertNil(CoordinateMapper.fromTuple([1, 2, 10, -5]))
        XCTAssertNil(CoordinateMapper.fromTuple([Double.nan, 0, 10, 10]))
        XCTAssertNil(CoordinateMapper.fromTuple([0, Double.infinity, 10, 10]))

        let rects = [
            CGRect(x: 10, y: 20, width: 30, height: 10),
            CGRect(x: 20, y: 35, width: 50, height: 15)
        ]
        let tuples = CoordinateMapper.toTuples(rects)
        XCTAssertEqual(CoordinateMapper.fromTuples(tuples), rects)
        XCTAssertEqual(
            CoordinateMapper.unionRect(fromTuples: tuples),
            CGRect(x: 10, y: 20, width: 60, height: 30)
        )
        XCTAssertNil(CoordinateMapper.unionRect(fromTuples: [[1, 2]]))
    }

    func testPageIndexConversionAndClamping() {
        XCTAssertEqual(CoordinateMapper.toOneBasedPage(0, pageCount: 5), 1)
        XCTAssertEqual(CoordinateMapper.toOneBasedPage(4, pageCount: 5), 5)
        XCTAssertNil(CoordinateMapper.toOneBasedPage(-1, pageCount: 5))
        XCTAssertNil(CoordinateMapper.toOneBasedPage(5, pageCount: 5))
        XCTAssertNil(CoordinateMapper.toOneBasedPage(0, pageCount: 0))

        XCTAssertEqual(CoordinateMapper.toZeroBasedPageIndex(1, pageCount: 5), 0)
        XCTAssertEqual(CoordinateMapper.toZeroBasedPageIndex(5, pageCount: 5), 4)
        XCTAssertNil(CoordinateMapper.toZeroBasedPageIndex(0, pageCount: 5))
        XCTAssertNil(CoordinateMapper.toZeroBasedPageIndex(6, pageCount: 5))
        XCTAssertNil(CoordinateMapper.toZeroBasedPageIndex(1, pageCount: 0))

        XCTAssertEqual(CoordinateMapper.clampOneBasedPage(0, pageCount: 5), 1)
        XCTAssertEqual(CoordinateMapper.clampOneBasedPage(-10, pageCount: 5), 1)
        XCTAssertEqual(CoordinateMapper.clampOneBasedPage(3, pageCount: 5), 3)
        XCTAssertEqual(CoordinateMapper.clampOneBasedPage(99, pageCount: 5), 5)
        XCTAssertEqual(CoordinateMapper.clampOneBasedPage(4, pageCount: 0), 1)
    }

    func testOverlayTopLeftOriginAvoidsAnchorOverlap() {
        let container = CGSize(width: 900, height: 700)
        // Anchor near top of PDF (in AppKit bottom-left coordinates: minY=520, maxY=550 -> SwiftUI top=150, bottom=180)
        let topAnchor = CGRect(x: 240, y: 520, width: 120, height: 30)
        let cardSize = CGSize(width: 360, height: 220)

        let belowOrigin = CoordinateMapper.overlayTopLeftOrigin(
            anchorRect: topAnchor,
            containerSize: container,
            overlaySize: cardSize,
            preferAbove: false,
            margin: 12,
            gap: 10
        )
        // SwiftUI bottom of anchor is 700 - 520 = 180, so card top must be 190 (>= 180 + 10)
        XCTAssertEqual(belowOrigin.y, 190, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(belowOrigin.x, 12)

        // Anchor near bottom of PDF (AppKit minY=40, maxY=70 -> SwiftUI top=630, bottom=660): must flip above anchor
        let bottomAnchor = CGRect(x: 240, y: 40, width: 120, height: 30)
        let flippedOrigin = CoordinateMapper.overlayTopLeftOrigin(
            anchorRect: bottomAnchor,
            containerSize: container,
            overlaySize: cardSize,
            preferAbove: false,
            margin: 12,
            gap: 10
        )
        // Card bottom (origin.y + height) must sit at swiftUITopY - gap = 630 - 10 = 620
        XCTAssertEqual(flippedOrigin.y + cardSize.height, 620, accuracy: 0.01)
    }

    private func makeBlankPDFData(pageCount: Int, pageSize: CGSize) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }
        for _ in 0..<pageCount {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
