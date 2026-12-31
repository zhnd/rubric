import Foundation
import Testing
@testable import Rubric

@Suite("LocalSchemeHandler")
struct LocalSchemeHandlerTests {
    @Test("Resolves root index, static assets, and clean routes while blocking traversal and symlink escapes")
    func resolvesValidRoutesAndBlocksEscapes() throws {
        let parentDir = try TestFixtures.makeTempDirectory(prefix: "scheme-handler")
        defer { try? FileManager.default.removeItem(at: parentDir) }

        let bundleRoot = parentDir.appendingPathComponent("web-bundle", isDirectory: true)
        let staticDir = bundleRoot.appendingPathComponent("_next/static", isDirectory: true)
        let nestedDir = bundleRoot.appendingPathComponent("guide", isDirectory: true)
        try FileManager.default.createDirectory(at: staticDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let indexFile = bundleRoot.appendingPathComponent("index.html")
        let jsFile = staticDir.appendingPathComponent("app.js")
        let cleanHtmlFile = bundleRoot.appendingPathComponent("chat.html")
        let nestedIndexFile = nestedDir.appendingPathComponent("index.html")
        let secretOutside = parentDir.appendingPathComponent("secret.txt")
        let symlinkEscape = bundleRoot.appendingPathComponent("escape.txt")

        try Data("<html>ok</html>".utf8).write(to: indexFile)
        try Data("console.log('ok')".utf8).write(to: jsFile)
        try Data("<html>chat</html>".utf8).write(to: cleanHtmlFile)
        try Data("<html>guide</html>".utf8).write(to: nestedIndexFile)
        try Data("TOP_SECRET".utf8).write(to: secretOutside)
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: secretOutside)

        let rootURL = try #require(URL(string: "rubric-app://localhost/"))
        #expect(
            LocalSchemeHandler.resolveBundleFileURL(requestURL: rootURL, bundleRootURL: bundleRoot)
                == indexFile.resolvingSymlinksInPath().standardizedFileURL
        )

        let jsURL = try #require(URL(string: "rubric-app://localhost/_next/static/app.js"))
        #expect(
            LocalSchemeHandler.resolveBundleFileURL(requestURL: jsURL, bundleRootURL: bundleRoot)
                == jsFile.resolvingSymlinksInPath().standardizedFileURL
        )

        // Next.js clean routes: /chat -> chat.html, /guide -> guide/index.html
        let chatURL = try #require(URL(string: "rubric-app://localhost/chat"))
        #expect(
            LocalSchemeHandler.resolveBundleFileURL(requestURL: chatURL, bundleRootURL: bundleRoot)
                == cleanHtmlFile.resolvingSymlinksInPath().standardizedFileURL
        )

        let guideURL = try #require(URL(string: "rubric-app://localhost/guide"))
        #expect(
            LocalSchemeHandler.resolveBundleFileURL(requestURL: guideURL, bundleRootURL: bundleRoot)
                == nestedIndexFile.resolvingSymlinksInPath().standardizedFileURL
        )

        // Path traversal & symlink escape MUST be rejected.
        let traversalURL = try #require(URL(string: "rubric-app://localhost/../secret.txt"))
        #expect(LocalSchemeHandler.resolveBundleFileURL(requestURL: traversalURL, bundleRootURL: bundleRoot) == nil)

        let encodedTraversalURL = try #require(URL(string: "rubric-app://localhost/%2e%2e/secret.txt"))
        #expect(LocalSchemeHandler.resolveBundleFileURL(requestURL: encodedTraversalURL, bundleRootURL: bundleRoot) == nil)

        let symlinkURL = try #require(URL(string: "rubric-app://localhost/escape.txt"))
        #expect(LocalSchemeHandler.resolveBundleFileURL(requestURL: symlinkURL, bundleRootURL: bundleRoot) == nil)

        let missingURL = try #require(URL(string: "rubric-app://localhost/does-not-exist.js"))
        #expect(LocalSchemeHandler.resolveBundleFileURL(requestURL: missingURL, bundleRootURL: bundleRoot) == nil)
    }

    @Test(
        "Maps common static asset extensions to exact MIME types",
        arguments: [
            ("html", "text/html; charset=utf-8"),
            ("js", "application/javascript; charset=utf-8"),
            ("css", "text/css; charset=utf-8"),
            ("json", "application/json; charset=utf-8"),
            ("svg", "image/svg+xml"),
            ("woff2", "font/woff2"),
            ("woff", "font/woff"),
            ("ttf", "font/ttf"),
            ("bin", "application/octet-stream")
        ]
    )
    func mapsMimeTypes(ext: String, expectedMime: String) {
        #expect(LocalSchemeHandler.mimeType(forExtension: ext) == expectedMime)
    }
}
