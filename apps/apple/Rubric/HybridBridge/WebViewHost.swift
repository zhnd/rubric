import AppKit
import OSLog
import SwiftUI
import WebKit

@MainActor
protocol PDFBridgeServing: AnyObject {
    var pageCount: Int { get }
    var currentPage: Int { get }
    @discardableResult
    func jumpTo(page: Int, rects: [[Double]]?, flash: Bool, recordHistory: Bool) -> Bool
    func getPageText(pages: [Int]) -> [String: String]
    func getOutline() -> [OutlineItem]
}

protocol A2ABridgeRouting: Sendable {
    func handleFetch(params: A2AFetchParams) async -> A2AFetchResult
    func startStream(
        params: A2AStreamStartParams,
        emit: @escaping @Sendable (A2AStreamEventPayload) async -> Void
    ) async -> A2AStreamStartResult
    func cancelStream(streamId: String, taskId: String?) async -> Bool
    func cancelAll() async
}

extension PDFNavigator: PDFBridgeServing {}
extension A2ALocalAgyAdapter: A2ABridgeRouting {}

@MainActor
protocol WebBridgeProtocol: AnyObject {
    func pushEvent(_ event: BridgePushEvent)
    func enqueueQuote(_ payload: AttachQuotePayload)
    func updateTheme(colorScheme: BridgeColorScheme, accentHex: String)
    func updateDocument(_ metadata: DocumentMetadata?)
    func teardown() async
}

@Observable
@MainActor
final class WebBridgeController: NSObject, WebBridgeProtocol, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "WebBridgeController")

    weak var webView: WKWebView?
    let navigator: any PDFBridgeServing
    let adapter: any A2ABridgeRouting

    var colorScheme: BridgeColorScheme
    var accentHex: String
    var documentMetadata: DocumentMetadata?
    var isPageReady: Bool = false
    var isInspectorLoadError: String?

    private var pendingQuotes: [AttachQuotePayload] = []
    var pendingQuoteCount: Int { pendingQuotes.count }
    private let remoteEndpointResolver: @MainActor (String) -> URL?
    private let externalURLOpener: @MainActor (URL) -> Bool
    private let remoteHTTPExecutor: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(
        navigator: any PDFBridgeServing,
        adapter: any A2ABridgeRouting,
        colorScheme: BridgeColorScheme = .light,
        accentHex: String = NSColor.controlAccentColor.rubricHexString,
        documentMetadata: DocumentMetadata? = nil,
        remoteEndpointResolver: @escaping @MainActor (String) -> URL? = { _ in nil },
        externalURLOpener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        remoteHTTPExecutor: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(for: $0)
        }
    ) {
        self.navigator = navigator
        self.adapter = adapter
        self.colorScheme = colorScheme
        self.accentHex = accentHex
        self.documentMetadata = documentMetadata
        self.remoteEndpointResolver = remoteEndpointResolver
        self.externalURLOpener = externalURLOpener
        self.remoteHTTPExecutor = remoteHTTPExecutor
        super.init()
    }

    func updateTheme(colorScheme: BridgeColorScheme, accentHex: String) {
        guard self.colorScheme != colorScheme || self.accentHex != accentHex else { return }
        self.colorScheme = colorScheme
        self.accentHex = accentHex
        if isPageReady {
            pushEvent(.themeChanged(ThemeChangedPayload(colorScheme: colorScheme, accentHex: accentHex)))
        }
    }

    func updateDocument(_ metadata: DocumentMetadata?) {
        self.documentMetadata = metadata
        if isPageReady {
            pushEvent(.documentChanged(currentDocumentMetadata()))
        }
    }

    func enqueueQuote(_ payload: AttachQuotePayload) {
        if isPageReady, webView != nil {
            pushEvent(.contextAttachQuote(payload))
        } else {
            pendingQuotes.append(payload)
        }
    }

    func pushEvent(_ event: BridgePushEvent) {
        guard let webView else { return }
        do {
            let jsonString = try event.encodeJSONString()
            guard let jsonData = jsonString.data(using: .utf8),
                  let jsonObject = try JSONSerialization.jsonObject(with: jsonData, options: []) as? [String: Any] else {
                return
            }
            webView.callAsyncJavaScript(
                "window.__rubricReceiveEvent?.(event);",
                arguments: ["event": jsonObject],
                in: nil,
                in: .page
            ) { result in
                if case .failure(let error) = result {
                    Self.logger.error("pushEvent JS dispatch failed for \(event.eventName, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            Self.logger.error("Failed to encode push event \(event.eventName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func resetForReload() {
        isPageReady = false
        isInspectorLoadError = nil
    }

    func markDismantled(webView dismantledView: WKWebView) {
        isPageReady = false
        if webView === dismantledView {
            webView = nil
        }
    }

    func teardown() async {
        pendingQuotes.removeAll()
        isPageReady = false
        webView = nil
        await adapter.cancelAll()
    }

    // MARK: - WKScriptMessageHandlerWithReply

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard message.name == RubricConstants.bridgeHandlerName else {
            replyHandler(nil, "[UNKNOWN_HANDLER] Unexpected script handler \(message.name)")
            return
        }

        guard let bodyDict = message.body as? [String: Any],
              let methodRaw = bodyDict["method"] as? String,
              let method = BridgeMethodName(rawValue: methodRaw) else {
            replyHandler(nil, "[INVALID_REQUEST] Missing or unknown bridge method")
            return
        }

        let paramsAny = bodyDict["params"] ?? [String: Any]()
        let paramsData: Data
        do {
            paramsData = try JSONSerialization.data(withJSONObject: paramsAny, options: [])
        } catch {
            replyHandler(nil, "[INVALID_PARAMS] Params could not be serialized: \(error.localizedDescription)")
            return
        }

        Task { @MainActor [weak self] in
            guard let self else {
                replyHandler(nil, "[DEALLOCATED] Bridge controller released")
                return
            }
            let outcome = await self.dispatchRPC(method: method, paramsData: paramsData)
            switch outcome {
            case .success(let value):
                replyHandler(value, nil)
            case .failure(let error):
                replyHandler(nil, error.message)
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        isInspectorLoadError = nil
        flushPendingQuotesIfReady()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error) {
        Self.logger.warning("WebView provisional navigation failed: \(error.localizedDescription, privacy: .public)")
        #if DEBUG
        if webView.url?.host == "localhost",
           let resourceURL = Bundle.main.resourceURL?.appendingPathComponent("web-bundle/index.html"),
           FileManager.default.fileExists(atPath: resourceURL.path),
           let fallbackURL = URL(string: "\(RubricConstants.localScheme)://\(RubricConstants.localHost)/index.html") {
            Self.logger.info("Falling back from localhost:3000 to bundled web-bundle")
            webView.load(URLRequest(url: fallbackURL))
            return
        }
        #endif
        isInspectorLoadError = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        Self.logger.error("WebView navigation failed: \(error.localizedDescription, privacy: .public)")
        isInspectorLoadError = error.localizedDescription
    }

    // MARK: - RPC Dispatch

    struct RPCError: Error, Equatable {
        let message: String
    }

    func dispatchRPC(
        method: BridgeMethodName,
        paramsData: Data
    ) async -> Result<Any, RPCError> {
        let decoder = JSONDecoder()

        do {
            switch method {
            case .pdfJumpTo:
                let params = try decoder.decode(PdfJumpToParams.self, from: paramsData)
                let ok = navigator.jumpTo(
                    page: params.page,
                    rects: params.rects,
                    flash: params.flash ?? true,
                    recordHistory: true
                )
                return try encodeReply(OkResult(ok: ok))

            case .pdfGetMetadata:
                if let meta = currentDocumentMetadata() {
                    return try encodeReply(meta)
                }
                return .success(NSNull())

            case .pdfGetPageText:
                let params = try decoder.decode(PdfGetPageTextParams.self, from: paramsData)
                let texts = navigator.getPageText(pages: params.pages)
                return try encodeReply(PdfGetPageTextResult(texts: texts))

            case .pdfGetOutline:
                let items = navigator.getOutline()
                return try encodeReply(PdfGetOutlineResult(items: items))

            case .a2aFetch:
                let params = try decoder.decode(A2AFetchParams.self, from: paramsData)
                if params.agentId == RubricConstants.localAgentId {
                    let result = await adapter.handleFetch(params: params)
                    return try encodeReply(result)
                }
                if let remoteBaseURL = remoteEndpointResolver(params.agentId) {
                    let remoteResult = await performRemoteFetch(baseURL: remoteBaseURL, params: params)
                    return try encodeReply(remoteResult)
                }
                return .failure(RPCError(message: "[UNKNOWN_AGENT] Unknown agentId: \(params.agentId)"))

            case .a2aStreamStart:
                let params = try decoder.decode(A2AStreamStartParams.self, from: paramsData)
                guard params.agentId == RubricConstants.localAgentId else {
                    return .failure(RPCError(message: "[UNSUPPORTED_AGENT] Streaming only supported for local-agy in Phase 1"))
                }
                let result = await adapter.startStream(params: params) { [weak self] payload in
                    await MainActor.run {
                        self?.pushEvent(.a2aStreamEvent(payload))
                    }
                }
                return try encodeReply(result)

            case .a2aStreamCancel:
                let params = try decoder.decode(A2AStreamCancelParams.self, from: paramsData)
                let cancelled = await adapter.cancelStream(streamId: params.streamId, taskId: params.taskId)
                return try encodeReply(A2AStreamCancelResult(cancelled: cancelled))

            case .appGetInitialState:
                isPageReady = true
                let state = AppInitialStateResult(
                    colorScheme: colorScheme,
                    accentHex: accentHex,
                    activeAgentId: RubricConstants.localAgentId,
                    docMeta: currentDocumentMetadata()
                )
                Task { @MainActor [weak self] in
                    self?.flushPendingQuotesIfReady()
                }
                return try encodeReply(state)

            case .appOpenExternalURL:
                let params = try decoder.decode(AppOpenExternalURLParams.self, from: paramsData)
                guard let url = URL(string: params.url),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else {
                    return try encodeReply(OkResult(ok: false))
                }
                let opened = externalURLOpener(url)
                return try encodeReply(OkResult(ok: opened))
            }
        } catch {
            return .failure(RPCError(message: "[BRIDGE_ERROR] \(error.localizedDescription)"))
        }
    }

    private func currentDocumentMetadata() -> DocumentMetadata? {
        guard let meta = documentMetadata else { return nil }
        let pageCount = max(navigator.pageCount, meta.pageCount, 1)
        let clampedPage = CoordinateMapper.clampOneBasedPage(navigator.currentPage, pageCount: pageCount)
        return DocumentMetadata(
            docId: meta.docId,
            title: meta.title,
            pageCount: pageCount,
            currentPage: clampedPage,
            a2aContextId: meta.a2aContextId
        )
    }

    private func flushPendingQuotesIfReady() {
        guard isPageReady, webView != nil, !pendingQuotes.isEmpty else { return }
        let queued = pendingQuotes
        pendingQuotes.removeAll()
        for quote in queued {
            pushEvent(.contextAttachQuote(quote))
        }
    }

    private func encodeReply<T: Encodable>(_ value: T) throws -> Result<Any, RPCError> {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return .success(obj)
    }

    private func performRemoteFetch(baseURL: URL, params: A2AFetchParams) async -> A2AFetchResult {
        let trimmedPath = params.path.hasPrefix("/") ? String(params.path.dropFirst()) : params.path
        let targetURL = trimmedPath.isEmpty ? baseURL : baseURL.appendingPathComponent(trimmedPath)
        var request = URLRequest(url: targetURL)
        request.httpMethod = params.method
        if let headers = params.headers {
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
        }
        if let body = params.body {
            request.httpBody = body.data(using: .utf8)
        }

        do {
            let (data, response) = try await remoteHTTPExecutor(request)
            let http = response as? HTTPURLResponse
            var respHeaders: [String: String] = [:]
            if let allHeaders = http?.allHeaderFields {
                for (key, value) in allHeaders {
                    respHeaders[String(describing: key)] = String(describing: value)
                }
            }
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            return A2AFetchResult(
                status: http?.statusCode ?? 200,
                headers: respHeaders,
                body: bodyText
            )
        } catch {
            let encodedErrorBody: String
            do {
                let data = try JSONEncoder().encode(["error": error.localizedDescription])
                encodedErrorBody = String(data: data, encoding: .utf8) ?? "{\"error\":\"Remote request failed\"}"
            } catch let encodeError {
                Self.logger.error("Failed encoding remote fetch error body: \(encodeError.localizedDescription, privacy: .public)")
                encodedErrorBody = "{\"error\":\"Remote request failed\"}"
            }
            return A2AFetchResult(
                status: 502,
                headers: ["Content-Type": "application/json"],
                body: encodedErrorBody
            )
        }
    }
}

struct WebViewHost: NSViewRepresentable {
    let controller: WebBridgeController
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> WKWebView {
        let userContentController = WKUserContentController()
        userContentController.addScriptMessageHandler(
            controller,
            contentWorld: .page,
            name: RubricConstants.bridgeHandlerName
        )

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContentController
        configuration.setURLSchemeHandler(LocalSchemeHandler(), forURLScheme: RubricConstants.localScheme)

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = controller
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        webView.isInspectable = true
        #endif

        controller.resetForReload()
        controller.webView = webView
        controller.updateTheme(
            colorScheme: colorScheme == .dark ? .dark : .light,
            accentHex: NSColor.controlAccentColor.rubricHexString
        )
        context.coordinator.observeSystemAccentColor()

        loadInitialPage(in: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        controller.webView = nsView
        controller.updateTheme(
            colorScheme: colorScheme == .dark ? .dark : .light,
            accentHex: NSColor.controlAccentColor.rubricHexString
        )
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(
            forName: RubricConstants.bridgeHandlerName,
            contentWorld: .page
        )
        nsView.navigationDelegate = nil
        coordinator.controller.markDismantled(webView: nsView)
    }

    private func loadInitialPage(in webView: WKWebView) {
        let bundledURL = URL(string: "\(RubricConstants.localScheme)://\(RubricConstants.localHost)/index.html")
        #if DEBUG
        if let devURL = URL(string: "http://localhost:3000") {
            Task { @MainActor [weak webView] in
                let isRubricDevServer = await Self.probeRubricDevServer(at: devURL)
                guard let webView else { return }
                if isRubricDevServer {
                    webView.load(URLRequest(url: devURL))
                } else if let bundledURL {
                    webView.load(URLRequest(url: bundledURL))
                }
            }
            return
        }
        #endif
        if let bundledURL {
            webView.load(URLRequest(url: bundledURL))
        }
    }

    #if DEBUG
    private nonisolated static func probeRubricDevServer(at url: URL) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.45
        config.timeoutIntervalForResource = 0.45
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 0.45
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                return false
            }
            return html.contains("Rubric 阅读助手") || html.contains("rubricBridge")
        } catch {
            return false
        }
    }
    #endif

    @MainActor
    final class Coordinator: NSObject {
        let controller: WebBridgeController
        private let tokenBox = ObserverTokenBox()

        init(controller: WebBridgeController) {
            self.controller = controller
            super.init()
        }

        func observeSystemAccentColor() {
            let token = NotificationCenter.default.addObserver(
                forName: NSColor.systemColorsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.controller.updateTheme(
                        colorScheme: self.controller.colorScheme,
                        accentHex: NSColor.controlAccentColor.rubricHexString
                    )
                }
            }
            tokenBox.setToken(token)
        }
    }
}

private final class ObserverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: NSObjectProtocol?

    func setToken(_ newToken: NSObjectProtocol) {
        lock.lock()
        if let old = token {
            NotificationCenter.default.removeObserver(old)
        }
        token = newToken
        lock.unlock()
    }

    deinit {
        lock.lock()
        let current = token
        token = nil
        lock.unlock()
        if let current {
            NotificationCenter.default.removeObserver(current)
        }
    }
}

extension NSColor {
    var rubricHexString: String {
        guard let rgb = usingColorSpace(.sRGB) else {
            return "#007AFF"
        }
        let r = Int((rgb.redComponent * 255.0).rounded())
        let g = Int((rgb.greenComponent * 255.0).rounded())
        let b = Int((rgb.blueComponent * 255.0).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}
