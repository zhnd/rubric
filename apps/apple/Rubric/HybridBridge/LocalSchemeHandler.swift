import Foundation
import OSLog
import WebKit

@MainActor
final class LocalSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "LocalSchemeHandler")

    private let bundleRootURL: URL?
    private var activeTaskIDs = Set<ObjectIdentifier>()
    private var stoppedTaskIDs = Set<ObjectIdentifier>()

    init(bundleRootURL: URL? = Bundle.main.resourceURL?.appendingPathComponent("web-bundle", isDirectory: true)) {
        self.bundleRootURL = bundleRootURL?.resolvingSymlinksInPath().standardizedFileURL
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        activeTaskIDs.insert(taskID)
        stoppedTaskIDs.remove(taskID)
        defer {
            activeTaskIDs.remove(taskID)
            stoppedTaskIDs.remove(taskID)
        }

        guard let requestURL = urlSchemeTask.request.url else {
            finishWithError(urlSchemeTask, taskID: taskID, code: URLError.badURL.rawValue, message: "Missing URL")
            return
        }

        guard let rootURL = bundleRootURL else {
            finishWithError(urlSchemeTask, taskID: taskID, code: URLError.fileDoesNotExist.rawValue, message: "Web bundle missing")
            return
        }

        guard let fileURL = Self.resolveBundleFileURL(requestURL: requestURL, bundleRootURL: rootURL) else {
            Self.logger.warning("Blocked or missing web-bundle path: \(requestURL.path, privacy: .public)")
            finishNotFound(urlSchemeTask, taskID: taskID, url: requestURL)
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            guard !stoppedTaskIDs.contains(taskID) else { return }

            let mimeType = Self.mimeType(forExtension: fileURL.pathExtension)
            let response = HTTPURLResponse(
                url: requestURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": mimeType,
                    "Content-Length": "\(data.count)",
                    "Cache-Control": "no-cache"
                ]
            ) ?? URLResponse(
                url: requestURL,
                mimeType: mimeType,
                expectedContentLength: data.count,
                textEncodingName: mimeType.hasPrefix("text/") ? "utf-8" : nil
            )

            guard !stoppedTaskIDs.contains(taskID) else { return }
            urlSchemeTask.didReceive(response)
            guard !stoppedTaskIDs.contains(taskID) else { return }
            urlSchemeTask.didReceive(data)
            guard !stoppedTaskIDs.contains(taskID) else { return }
            urlSchemeTask.didFinish()
            stoppedTaskIDs.remove(taskID)
        } catch {
            Self.logger.error("Failed reading web-bundle file \(fileURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            finishNotFound(urlSchemeTask, taskID: taskID, url: requestURL)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        if activeTaskIDs.contains(taskID) {
            stoppedTaskIDs.insert(taskID)
        }
    }

    nonisolated static func resolveBundleFileURL(requestURL: URL, bundleRootURL: URL) -> URL? {
        let root = bundleRootURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPathWithSlash = root.path.hasSuffix("/") ? root.path : root.path + "/"

        var rawPath = requestURL.path
        while rawPath.hasPrefix("/") {
            rawPath.removeFirst()
        }
        if rawPath.isEmpty {
            rawPath = "index.html"
        }

        let candidate = root.appendingPathComponent(rawPath).standardizedFileURL
        guard candidate.path == root.path || candidate.path.hasPrefix(rootPathWithSlash) else {
            return nil
        }

        func validatedExistingFile(_ url: URL) -> URL? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(rootPathWithSlash) else { return nil }
            return resolved
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir) {
            if isDir.boolValue {
                return validatedExistingFile(candidate.appendingPathComponent("index.html").standardizedFileURL)
            }
            return validatedExistingFile(candidate)
        }

        // Next.js static export clean-route fallback (e.g. /chat -> /chat.html or /chat/index.html)
        if candidate.pathExtension.isEmpty {
            if let htmlCandidate = validatedExistingFile(candidate.appendingPathExtension("html").standardizedFileURL) {
                return htmlCandidate
            }
            if let dirIndexCandidate = validatedExistingFile(candidate.appendingPathComponent("index.html").standardizedFileURL) {
                return dirIndexCandidate
            }
        }

        return nil
    }

    nonisolated static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "ico": return "image/x-icon"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    private func finishNotFound(_ task: any WKURLSchemeTask, taskID: ObjectIdentifier, url: URL) {
        guard !stoppedTaskIDs.contains(taskID) else { return }
        let body = Data("Not Found".utf8)
        if let response = HTTPURLResponse(
            url: url,
            statusCode: 404,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/plain; charset=utf-8", "Content-Length": "\(body.count)"]
        ) {
            task.didReceive(response)
            guard !stoppedTaskIDs.contains(taskID) else { return }
            task.didReceive(body)
            guard !stoppedTaskIDs.contains(taskID) else { return }
            task.didFinish()
        } else {
            finishWithError(task, taskID: taskID, code: URLError.fileDoesNotExist.rawValue, message: "Not Found")
        }
        stoppedTaskIDs.remove(taskID)
    }

    private func finishWithError(
        _ task: any WKURLSchemeTask,
        taskID: ObjectIdentifier,
        code: Int,
        message: String
    ) {
        guard !stoppedTaskIDs.contains(taskID) else { return }
        let error = NSError(
            domain: NSURLErrorDomain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
        task.didFailWithError(error)
        stoppedTaskIDs.remove(taskID)
    }
}
