import XCTest
@testable import Rubric

final class ReaderSearchControllerTests: XCTestCase {
    @MainActor
    func testQueryChangeSearchesAndJumpsToFirstMatchAndEmptyClears() {
        let sampleMatches = [
            PDFSearchMatch(page: 1, rects: [[10, 20, 50, 12]], snippet: "Attention first"),
            PDFSearchMatch(page: 4, rects: [[12, 30, 60, 12]], snippet: "Attention second")
        ]
        var capturedQueries: [(String, Bool)] = []
        var clearCount = 0
        var jumpedPages: [Int] = []

        let controller = ReaderSearchController(
            performSearch: { query, caseSensitive in
                capturedQueries.append((query, caseSensitive))
                return sampleMatches
            },
            clearResults: {
                clearCount += 1
            },
            jumpToMatch: { match in
                jumpedPages.append(match.page)
            }
        )

        controller.present()
        XCTAssertTrue(controller.isPresented)

        controller.query = "Attention"
        controller.caseSensitive = true
        controller.handleQueryChanged()

        XCTAssertEqual(capturedQueries.count, 1)
        XCTAssertEqual(capturedQueries.first?.0, "Attention")
        XCTAssertEqual(capturedQueries.first?.1, true)
        XCTAssertEqual(controller.matches.count, 2)
        XCTAssertEqual(controller.activeIndex, 0)
        XCTAssertEqual(jumpedPages, [1])

        // Whitespace-only query clears results instead of running search
        controller.query = "   \n "
        controller.handleQueryChanged()

        XCTAssertEqual(clearCount, 1)
        XCTAssertTrue(controller.matches.isEmpty)
        XCTAssertEqual(controller.activeIndex, 0)
    }

    @MainActor
    func testCircularStepWrapsForwardAndBackwardAndDismissResetsState() {
        let sampleMatches = [
            PDFSearchMatch(page: 2, rects: [], snippet: "Match A"),
            PDFSearchMatch(page: 5, rects: [], snippet: "Match B"),
            PDFSearchMatch(page: 9, rects: [], snippet: "Match C")
        ]
        var jumpedPages: [Int] = []
        var clearCount = 0

        let controller = ReaderSearchController(
            performSearch: { _, _ in sampleMatches },
            clearResults: { clearCount += 1 },
            jumpToMatch: { jumpedPages.append($0.page) }
        )

        controller.present()
        controller.isResultsExpanded = true
        controller.query = "Match"
        controller.handleQueryChanged()
        XCTAssertEqual(controller.activeIndex, 0)

        // Wrap backward from 0 -> 2
        controller.step(delta: -1)
        XCTAssertEqual(controller.activeIndex, 2)
        XCTAssertEqual(jumpedPages.last, 9)

        // Wrap forward from 2 -> 0
        controller.step(delta: 1)
        XCTAssertEqual(controller.activeIndex, 0)
        XCTAssertEqual(jumpedPages.last, 2)

        // Out-of-bounds selectMatch is safely ignored
        controller.selectMatch(at: 99)
        XCTAssertEqual(controller.activeIndex, 0)

        controller.dismiss()
        XCTAssertFalse(controller.isPresented)
        XCTAssertFalse(controller.isResultsExpanded)
        XCTAssertTrue(controller.matches.isEmpty)
        XCTAssertEqual(controller.activeIndex, 0)
        XCTAssertEqual(clearCount, 1)
    }
}
