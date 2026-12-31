import Foundation
import WebKit
import XCTest
@testable import Rubric

@MainActor
private final class StubPDFBridgeService: PDFBridgeServing {
    var pageCount: Int = 12
    var currentPage: Int = 3
    var jumpCalls: [(page: Int, rects: [[Double]]?, flash: Bool, recordHistory: Bool)] = []
    var jumpResult: Bool = true
    var pageTexts: [Int: String] = [1: "Intro text", 4: "Attention text"]
    var outline: [OutlineItem] = [
        OutlineItem(title: "1 Introduction", page: 1, children: [])
    ]

    func jumpTo(page: Int, rects: [[Double]]?, flash: Bool, recordHistory: Bool) -> Bool {
        jumpCalls.append((page, rects, flash, recordHistory))
        if jumpResult {
            currentPage = page
        }
        return jumpResult
    }

    func getPageText(pages: [Int]) -> [String: String] {
        var result: [String: String] = [:]
        for page in pages {
            if let text = pageTexts[page] {
                result["\(page)"] = text
            }
        }
        return result
    }

    func getOutline() -> [OutlineItem] {
        outline
    }
}

private actor FakeA2ABridgeRouter: A2ABridgeRouting {
    var fetchCalls: [A2AFetchParams] = []
    var streamStartCalls: [A2AStreamStartParams] = []
    var cancelCalls: [(streamId: String, taskId: String?)] = []
    var cancelAllCount: Int = 0
    var fetchResponse = A2AFetchResult(status: 200, headers: ["content-type": "application/json"], body: "{\"ok\":true}")

    func handleFetch(params: A2AFetchParams) async -> A2AFetchResult {
        fetchCalls.append(params)
        return fetchResponse
    }

    func startStream(
        params: A2AStreamStartParams,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async -> A2AStreamStartResult {
        streamStartCalls.append(params)
        await emit(A2AStreamEventPayload(streamId: params.streamId, kind: .done, payload: nil, message: nil))
        return A2AStreamStartResult(started: true)
    }

    func cancelStream(streamId: String, taskId: String?) async -> Bool {
        cancelCalls.append((streamId, taskId))
        return true
    }

    func cancelAll() async {
        cancelAllCount += 1
    }
}

private struct MockNetworkError: LocalizedError {
    let errorDescription: String?
}

final class WebBridgeControllerTests: XCTestCase {
    @MainActor
    func testDismantleQueuesQuotesAndReattachFlushesWhenReady() {
        let navigator = StubPDFBridgeService()
        let adapter = FakeA2ABridgeRouter()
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
    func testTeardownClearsPendingQuotesAndCancelsAdapter() async {
        let adapter = FakeA2ABridgeRouter()
        let controller = WebBridgeController(
            navigator: StubPDFBridgeService(),
            adapter: adapter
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
        let cancelAllCount = await adapter.cancelAllCount
        XCTAssertEqual(cancelAllCount, 1)
    }

    @MainActor
    func testPDFAndInitialStateRPCRouting() async throws {
        let navigator = StubPDFBridgeService()
        navigator.pageCount = 15
        navigator.currentPage = 4
        let adapter = FakeA2ABridgeRouter()
        let meta = DocumentMetadata(
            docId: "doc-1",
            title: "Attention Paper",
            pageCount: 15,
            currentPage: 1,
            a2aContextId: "conv-1"
        )
        let controller = WebBridgeController(
            navigator: navigator,
            adapter: adapter,
            colorScheme: .dark,
            accentHex: "#0A84FF",
            documentMetadata: meta
        )

        // 1. app.getInitialState marks page ready and reflects live navigator page
        let initOutcome = await controller.dispatchRPC(method: .appGetInitialState, paramsData: Data("{}".utf8))
        let initDict = try XCTUnwrap(try initOutcome.get() as? [String: Any])
        XCTAssertTrue(controller.isPageReady)
        XCTAssertEqual(initDict["colorScheme"] as? String, "dark")
        XCTAssertEqual(initDict["accentHex"] as? String, "#0A84FF")
        let initDoc = try XCTUnwrap(initDict["docMeta"] as? [String: Any])
        XCTAssertEqual(initDoc["currentPage"] as? Int, 4)

        // 2. pdf.jumpTo forwards parameters with recordHistory = true
        let jumpData = try JSONEncoder().encode(PdfJumpToParams(page: 7, rects: [[1, 2, 3, 4]], flash: false))
        let jumpOutcome = await controller.dispatchRPC(method: .pdfJumpTo, paramsData: jumpData)
        let jumpDict = try XCTUnwrap(try jumpOutcome.get() as? [String: Any])
        XCTAssertEqual(jumpDict["ok"] as? Bool, true)
        XCTAssertEqual(navigator.jumpCalls.count, 1)
        XCTAssertEqual(navigator.jumpCalls.first?.page, 7)
        XCTAssertEqual(navigator.jumpCalls.first?.flash, false)
        XCTAssertEqual(navigator.jumpCalls.first?.recordHistory, true)

        // 3. pdf.getPageText & pdf.getOutline
        let pageTextData = try JSONEncoder().encode(PdfGetPageTextParams(pages: [1, 4, 99]))
        let pageTextOutcome = await controller.dispatchRPC(method: .pdfGetPageText, paramsData: pageTextData)
        let pageTextDict = try XCTUnwrap(try pageTextOutcome.get() as? [String: Any])
        let texts = try XCTUnwrap(pageTextDict["texts"] as? [String: String])
        XCTAssertEqual(texts["1"], "Intro text")
        XCTAssertEqual(texts["4"], "Attention text")
        XCTAssertNil(texts["99"])

        let outlineOutcome = await controller.dispatchRPC(method: .pdfGetOutline, paramsData: Data("{}".utf8))
        let outlineDict = try XCTUnwrap(try outlineOutcome.get() as? [String: Any])
        let items = try XCTUnwrap(outlineDict["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["title"] as? String, "1 Introduction")

        // 4. pdf.getMetadata returns NSNull when no document is active
        controller.updateDocument(nil)
        let emptyMetaOutcome = await controller.dispatchRPC(method: .pdfGetMetadata, paramsData: Data("{}".utf8))
        XCTAssertTrue(try emptyMetaOutcome.get() is NSNull)
    }

    @MainActor
    func testOpenExternalURLWhitelistBlocksUnsafeSchemes() async throws {
        var openedURLs: [URL] = []
        let controller = WebBridgeController(
            navigator: StubPDFBridgeService(),
            adapter: FakeA2ABridgeRouter(),
            externalURLOpener: { url in
                openedURLs.append(url)
                return true
            }
        )

        for unsafe in ["javascript:alert(1)", "file:///etc/passwd", "mailto:test@example.com", "not a url"] {
            let data = try JSONEncoder().encode(AppOpenExternalURLParams(url: unsafe))
            let outcome = await controller.dispatchRPC(method: .appOpenExternalURL, paramsData: data)
            let dict = try XCTUnwrap(try outcome.get() as? [String: Any])
            XCTAssertEqual(dict["ok"] as? Bool, false, "Expected unsafe URL \(unsafe) to be rejected")
        }
        XCTAssertTrue(openedURLs.isEmpty)

        let safeData = try JSONEncoder().encode(AppOpenExternalURLParams(url: "https://arxiv.org/abs/1706.03762"))
        let safeOutcome = await controller.dispatchRPC(method: .appOpenExternalURL, paramsData: safeData)
        let safeDict = try XCTUnwrap(try safeOutcome.get() as? [String: Any])
        XCTAssertEqual(safeDict["ok"] as? Bool, true)
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["https://arxiv.org/abs/1706.03762"])
    }

    @MainActor
    func testA2AFetchStreamAndRemoteErrorJSONSafety() async throws {
        let adapter = FakeA2ABridgeRouter()
        let controller = WebBridgeController(
            navigator: StubPDFBridgeService(),
            adapter: adapter,
            remoteEndpointResolver: { agentId in
                agentId == "remote-agent" ? URL(string: "https://agent.example.com") : nil
            },
            remoteHTTPExecutor: { _ in
                throw MockNetworkError(errorDescription: "TLS failed: \"bad cert\"\nline2")
            }
        )

        // Local agent fetch routes to adapter
        let localFetch = try JSONEncoder().encode(
            A2AFetchParams(agentId: RubricConstants.localAgentId, path: "/.well-known/agent-card.json", method: "GET", headers: nil, body: nil)
        )
        let localOutcome = await controller.dispatchRPC(method: .a2aFetch, paramsData: localFetch)
        let localDict = try XCTUnwrap(try localOutcome.get() as? [String: Any])
        XCTAssertEqual(localDict["status"] as? Int, 200)
        let fetchCount = await adapter.fetchCalls.count
        XCTAssertEqual(fetchCount, 1)

        // Unknown agent returns structured failure
        let unknownFetch = try JSONEncoder().encode(
            A2AFetchParams(agentId: "missing-agent", path: "/", method: "GET", headers: nil, body: nil)
        )
        let unknownOutcome = await controller.dispatchRPC(method: .a2aFetch, paramsData: unknownFetch)
        if case .failure(let err) = unknownOutcome {
            XCTAssertTrue(err.message.contains("[UNKNOWN_AGENT]"))
        } else {
            XCTFail("Expected failure for unknown agent")
        }

        // Remote agent failure produces valid escaped JSON even with quotes and newlines in error message
        let remoteFetch = try JSONEncoder().encode(
            A2AFetchParams(agentId: "remote-agent", path: "/rpc", method: "POST", headers: ["X-Test": "1"], body: "{}")
        )
        let remoteOutcome = await controller.dispatchRPC(method: .a2aFetch, paramsData: remoteFetch)
        let remoteDict = try XCTUnwrap(try remoteOutcome.get() as? [String: Any])
        XCTAssertEqual(remoteDict["status"] as? Int, 502)
        let bodyString = try XCTUnwrap(remoteDict["body"] as? String)
        let decodedError = try JSONDecoder().decode([String: String].self, from: Data(bodyString.utf8))
        XCTAssertEqual(decodedError["error"], "TLS failed: \"bad cert\"\nline2")

        // Stream start & cancel delegate to adapter
        let startData = try JSONEncoder().encode(
            A2AStreamStartParams(streamId: "s-1", agentId: RubricConstants.localAgentId, body: "{}", headers: nil)
        )
        let startOutcome = await controller.dispatchRPC(method: .a2aStreamStart, paramsData: startData)
        let startDict = try XCTUnwrap(try startOutcome.get() as? [String: Any])
        XCTAssertEqual(startDict["started"] as? Bool, true)

        let cancelData = try JSONEncoder().encode(A2AStreamCancelParams(streamId: "s-1", taskId: "t-1"))
        let cancelOutcome = await controller.dispatchRPC(method: .a2aStreamCancel, paramsData: cancelData)
        let cancelDict = try XCTUnwrap(try cancelOutcome.get() as? [String: Any])
        XCTAssertEqual(cancelDict["cancelled"] as? Bool, true)
        let cancelCalls = await adapter.cancelCalls
        XCTAssertEqual(cancelCalls.count, 1)
        XCTAssertEqual(cancelCalls.first?.streamId, "s-1")
        XCTAssertEqual(cancelCalls.first?.taskId, "t-1")
    }

    func testResolveRemoteURLPreservesQueryStringsWithoutEncodingQuestionMark() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://agent.example.com/a2a"))
        let resolved = WebBridgeController.resolveRemoteURL(baseURL: baseURL, path: "/tasks?limit=10&cursor=abc")
        XCTAssertEqual(resolved.absoluteString, "https://agent.example.com/tasks?limit=10&cursor=abc")
    }
}
