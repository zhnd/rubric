import AppKit
import SwiftUI
import WebKit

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
        if controller.webView !== nsView {
            controller.webView = nsView
        }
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
        private let tokenBag = ObserverTokenBag()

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
            tokenBag.replace(with: [token])
        }
    }
}
