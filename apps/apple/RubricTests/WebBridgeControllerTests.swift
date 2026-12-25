import WebKit
import XCTest
@testable import Rubric

final class WebBridgeControllerTests: XCTestCase {
    @MainActor
    func testDismantleQueuesQuotesAndReattachFlushesWhenReady() {
        let navigator = PDFNavigator()
        let adapter = A2ALocalAgyAdapter()
        let controller = WebBridgeController(navigator: navigator, adapter: adapter)

        let firstWebView = WKWebView(frame: .zero)
        controller.webView = firstWebView
        controller.isPageReady = true
        XCTAssertTrue(controller.isPageReady)
        XCTAssertTrue(controller.webView === firstWebView)

        // Simulate .inspector dismissal dismantling the WKWebView
        controller.markDismantled(webView: firstWebView)
        XCTAssertFalse(controller.isPageReady)
        XCTAssertNil(controller.webView)

        // Enqueue quote while inspector is closed / dismantled -> must queue, not drop
        let quote = AttachQuotePayload(
            text: "Attention Is All You Need",
            page: 3,
            rects: [[72, 500, 220, 16]],
            mode: .ask
        )
        controller.enqueueQuote(quote)
        XCTAssertEqual(controller.pendingQuoteCount, 1)

        // Re-open inspector with a fresh WKWebView
        let secondWebView = WKWebView(frame: .zero)
        controller.resetForReload()
        controller.webView = secondWebView

        // Before app.getInitialState sets isPageReady = true, didFinish must not prematurely drop/flush
        controller.webView(secondWebView, didFinish: nil)
        XCTAssertEqual(controller.pendingQuoteCount, 1)

        // Simulate JS readiness (app.getInitialState) + navigation completion flushing the queue
        controller.isPageReady = true
        controller.webView(secondWebView, didFinish: nil)
        XCTAssertEqual(controller.pendingQuoteCount, 0)

        // Dismantling the stale firstWebView does not clear the newer secondWebView reference
        controller.markDismantled(webView: firstWebView)
        XCTAssertTrue(controller.webView === secondWebView)
    }

    @MainActor
    func testTeardownClearsPendingQuotesAndResetsState() async {
        let controller = WebBridgeController(
            navigator: PDFNavigator(),
            adapter: A2ALocalAgyAdapter()
        )
        let webView = WKWebView(frame: .zero)
        controller.webView = webView
        controller.enqueueQuote(
            AttachQuotePayload(
                text: "Queued quote",
                page: 1,
                rects: [],
                mode: .deepTranslate
            )
        )
        XCTAssertEqual(controller.pendingQuoteCount, 1)

        await controller.teardown()
        XCTAssertEqual(controller.pendingQuoteCount, 0)
        XCTAssertFalse(controller.isPageReady)
        XCTAssertNil(controller.webView)
    }
}
