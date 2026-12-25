import AppKit
import CoreGraphics
import CoreText
import PDFKit
import XCTest
@testable import Rubric

final class SyntheticTwoColumnPDFTests: XCTestCase {
    @MainActor
    func testSyntheticTwoColumnPDFNavigatorCleanerAndCoordinateMapperEndToEnd() throws {
        let pdfData = makeSyntheticTwoColumnPDF()
        let document = try XCTUnwrap(PDFDocument(data: pdfData))
        XCTAssertEqual(document.pageCount, 2)

        let page1 = try XCTUnwrap(document.page(at: 0))
        let page2 = try XCTUnwrap(document.page(at: 1))

        // Attach outline with a valid page-1 node, a nil-destination node (must be skipped), and a valid page-2 node.
        let root = PDFOutline()
        let item1 = PDFOutline()
        item1.label = "1. Two-Column Introduction"
        item1.destination = PDFDestination(page: page1, at: CGPoint(x: 48, y: 720))
        root.insertChild(item1, at: 0)

        let brokenNode = PDFOutline()
        brokenNode.label = "Orphan Nil Destination"
        brokenNode.destination = nil
        root.insertChild(brokenNode, at: 1)

        let item2 = PDFOutline()
        item2.label = "2. Conclusion"
        item2.destination = PDFDestination(page: page2, at: CGPoint(x: 48, y: 720))
        root.insertChild(item2, at: 2)
        document.outlineRoot = root

        let pdfView = RubricNSView(frame: NSRect(x: 0, y: 0, width: 700, height: 900))
        let navigator = PDFNavigator()
        navigator.attach(pdfView: pdfView)
        navigator.load(document: document, initialPageIndex: 0, initialScaleFactor: 1.0)
        pdfView.layoutSubtreeIfNeeded()

        // 1. Outline skipping nil-destination nodes
        let outline = navigator.getOutline()
        XCTAssertEqual(outline.count, 2)
        XCTAssertEqual(outline[0].title, "1. Two-Column Introduction")
        XCTAssertEqual(outline[0].page, 1)
        XCTAssertEqual(outline[1].title, "2. Conclusion")
        XCTAssertEqual(outline[1].page, 2)

        // 2. getPageText deduplication, out-of-range filtering, and 1-based string keys
        let texts = navigator.getPageText(pages: [2, 1, 2, 0, -1, 99])
        XCTAssertEqual(Set(texts.keys), Set(["1", "2"]))
        XCTAssertTrue(texts["1"]?.contains("transformer") ?? false)
        XCTAssertTrue(texts["2"]?.contains("Conclusion and future work") ?? false)

        // 3. jumpTo boundary checks
        XCTAssertFalse(navigator.jumpTo(page: 0, rects: nil, flash: false))
        XCTAssertFalse(navigator.jumpTo(page: 3, rects: nil, flash: false))
        XCTAssertTrue(navigator.jumpTo(page: 2, rects: nil, flash: false))
        XCTAssertEqual(navigator.currentPage, 2)
        XCTAssertTrue(navigator.jumpTo(page: 1, rects: [[48, 620, 220, 90]], flash: false))
        XCTAssertEqual(navigator.currentPage, 1)

        // 4. Full-page selection -> AcademicTextCleaner + CoordinateMapper integration
        let fullSelection = try XCTUnwrap(page1.selection(for: page1.bounds(for: .mediaBox)))
        pdfView.currentSelection = fullSelection
        navigator.refreshSelectionContext(from: pdfView)

        let context = try XCTUnwrap(navigator.selectionContext)
        XCTAssertEqual(context.page, 1)
        XCTAssertTrue(context.cleanedText.contains("transformer"))

        let leftIdx = context.cleanedText.range(of: "Neural architectures")?.lowerBound
        let rightIdx = context.cleanedText.range(of: "Experimental evaluation")?.lowerBound
        XCTAssertNotNil(leftIdx)
        XCTAssertNotNil(rightIdx)
        if let leftIdx, let rightIdx {
            XCTAssertLessThan(leftIdx, rightIdx)
        }

        // Verify pageRects round-trip through CoordinateMapper with active RubricNSView
        let firstPageRect = try XCTUnwrap(CoordinateMapper.fromTuple(try XCTUnwrap(context.pageRects.first)))
        let viewRect = CoordinateMapper.convertToView(firstPageRect, on: page1, in: pdfView)
        let roundTripped = CoordinateMapper.convertToPage(viewRect, on: page1, in: pdfView)
        XCTAssertEqual(roundTripped.origin.x, firstPageRect.origin.x, accuracy: 0.05)
        XCTAssertEqual(roundTripped.origin.y, firstPageRect.origin.y, accuracy: 0.05)
        XCTAssertEqual(roundTripped.size.width, firstPageRect.size.width, accuracy: 0.05)
        XCTAssertEqual(roundTripped.size.height, firstPageRect.size.height, accuracy: 0.05)
    }

    private func makeSyntheticTwoColumnPDF() -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

        // Page 1: Two distinct columns rendered via CoreText
        ctx.beginPDFPage(nil)
        drawText(
            "Neural architectures use trans-\nformer blocks for sequence\nmodeling across modalities.",
            in: CGRect(x: 48, y: 560, width: 210, height: 160),
            context: ctx
        )
        drawText(
            "Experimental evaluation on\ndownstream benchmarks confirms\nsubstantial accuracy gains.",
            in: CGRect(x: 340, y: 560, width: 210, height: 160),
            context: ctx
        )
        ctx.endPDFPage()

        // Page 2: Single-column conclusion
        ctx.beginPDFPage(nil)
        drawText(
            "Conclusion and future work on\nscalable inference.",
            in: CGRect(x: 48, y: 600, width: 480, height: 120),
            context: ctx
        )
        ctx.endPDFPage()

        ctx.closePDF()
        return data as Data
    }

    private func drawText(_ string: String, in rect: CGRect, context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font
        ]
        let attributed = NSAttributedString(string: string, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attributed.length), path, nil)
        CTFrameDraw(frame, context)
    }
}
