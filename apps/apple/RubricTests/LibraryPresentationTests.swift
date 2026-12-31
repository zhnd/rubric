import AppKit
import PDFKit
import SwiftUI
import XCTest
@testable import Rubric

final class LibraryPresentationTests: XCTestCase {
    func testConciseRelativeDateFormattingInChinese() {
        // Fixed historical reference date (2025-10-09 12:00:00 UTC) so "昨天" must respect injected `now`.
        let now = Date(timeIntervalSince1970: 1_760_011_200)

        XCTAssertEqual(LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-15), now: now), "刚刚")
        XCTAssertEqual(LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-17 * 60 - 19), now: now), "17 分钟前")
        XCTAssertEqual(LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-3 * 3600), now: now), "3 小时前")
        XCTAssertEqual(LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-26 * 3600), now: now), "昨天")
        XCTAssertEqual(LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-3 * 24 * 3600), now: now), "3 天前")

        let twoWeeksAgo = LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-14 * 24 * 3600), now: now)
        XCTAssertTrue(twoWeeksAgo.contains("月") && twoWeeksAgo.contains("日"))
        XCTAssertFalse(twoWeeksAgo.contains("年"))

        let lastYear = LibraryDateFormatter.conciseRelativeString(from: now.addingTimeInterval(-400 * 24 * 3600), now: now)
        XCTAssertTrue(lastYear.contains("年") && lastYear.contains("月") && lastYear.contains("日"))
    }

    func testReadingProgressCalculation() {
        let base = DocumentRecord(
            title: "Test Paper",
            fileURLString: "file:///tmp/test.pdf",
            bookmarkData: Data(),
            fileHash: "h1",
            pageCount: 10,
            lastPageIndex: 0
        )
        XCTAssertEqual(LibraryDateFormatter.readingProgress(for: base), 0.0, accuracy: 0.0001)

        base.lastPageIndex = 4
        XCTAssertEqual(LibraryDateFormatter.readingProgress(for: base), 0.5, accuracy: 0.0001)

        base.lastPageIndex = 9
        XCTAssertEqual(LibraryDateFormatter.readingProgress(for: base), 1.0, accuracy: 0.0001)
    }

    func testFiltersAndSorting() {
        let now = Date()
        let recentInProgress = DocumentRecord(
            title: "Beta Paper",
            fileURLString: "file:///tmp/b.pdf",
            bookmarkData: Data(),
            fileHash: "b",
            pageCount: 20,
            lastPageIndex: 4,
            lastOpenedAt: now.addingTimeInterval(-600),
            a2aContextId: "conv-1"
        )
        let oldUnread = DocumentRecord(
            title: "Alpha Paper",
            fileURLString: "file:///tmp/a.pdf",
            bookmarkData: Data(),
            fileHash: "a",
            pageCount: 5,
            lastPageIndex: 0,
            lastOpenedAt: now.addingTimeInterval(-20 * 24 * 3600),
            a2aContextId: nil
        )
        let docs = [recentInProgress, oldUnread]

        XCTAssertTrue(LibraryFilter.all.matches(recentInProgress, now: now))
        XCTAssertTrue(LibraryFilter.all.matches(oldUnread, now: now))
        XCTAssertTrue(LibraryFilter.recent.matches(recentInProgress, now: now))
        XCTAssertFalse(LibraryFilter.recent.matches(oldUnread, now: now))
        XCTAssertTrue(LibraryFilter.inProgress.matches(recentInProgress, now: now))
        XCTAssertFalse(LibraryFilter.inProgress.matches(oldUnread, now: now))
        XCTAssertTrue(LibraryFilter.withAgent.matches(recentInProgress, now: now))
        XCTAssertFalse(LibraryFilter.withAgent.matches(oldUnread, now: now))

        XCTAssertEqual(LibrarySortOrder.title.sort(docs).map(\.title), ["Alpha Paper", "Beta Paper"])
        XCTAssertEqual(LibrarySortOrder.pageCount.sort(docs).map(\.title), ["Beta Paper", "Alpha Paper"])
        XCTAssertEqual(LibrarySortOrder.lastOpened.sort(docs).map(\.title), ["Beta Paper", "Alpha Paper"])
    }

    @MainActor
    func testThumbnailCacheAndOffscreenLibraryCardSnapshot() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rubric-lib-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pdfURL = tempDir.appendingPathComponent("sample-paper.pdf")
        try makeSamplePDF(at: pdfURL)

        let cacheKey = "test-cover-\(UUID().uuidString)"
        let gridSize = CGSize(width: 360, height: 486)
        let rowSize = CGSize(width: 144, height: 192)
        let rowCover = await LibraryThumbnailCache.shared.thumbnail(for: pdfURL, cacheKey: cacheKey, targetPixelSize: rowSize)
        XCTAssertNotNil(rowCover)
        // Row-resolution cache entry must not collide with grid-resolution cache lookup.
        XCTAssertNil(LibraryThumbnailCache.shared.cachedThumbnail(cacheKey: cacheKey, targetPixelSize: gridSize))

        let cover = await LibraryThumbnailCache.shared.thumbnail(for: pdfURL, cacheKey: cacheKey, targetPixelSize: gridSize)
        XCTAssertNotNil(cover)
        XCTAssertNotNil(LibraryThumbnailCache.shared.cachedThumbnail(cacheKey: cacheKey, targetPixelSize: gridSize))

        LibraryThumbnailCache.shared.invalidate(cacheKey: cacheKey)
        XCTAssertNil(LibraryThumbnailCache.shared.cachedThumbnail(cacheKey: cacheKey, targetPixelSize: gridSize))
        XCTAssertNil(LibraryThumbnailCache.shared.cachedThumbnail(cacheKey: cacheKey, targetPixelSize: rowSize))

        let record = DocumentRecord(
            title: "Agentic Bug Reproduction for Effective Automated Program Repair at Google",
            author: "Runxiang Cheng, Michele Tufano, Jürgen Cito",
            fileURLString: pdfURL.absoluteString,
            bookmarkData: Data(),
            fileHash: "sample-hash",
            pageCount: 11,
            lastPageIndex: 3,
            lastOpenedAt: Date().addingTimeInterval(-17 * 60),
            a2aContextId: "conv-sample"
        )

        let preview = VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 24) {
                LibraryBookCard(
                    document: record,
                    onOpen: {},
                    onRevealInFinder: {},
                    onRelocate: {},
                    onDelete: {}
                )
                .frame(width: 184)
            }
            LibraryDocumentRow(
                document: record,
                onOpen: {},
                onRevealInFinder: {},
                onRelocate: {},
                onDelete: {}
            )
            .frame(width: 680)
        }
        .padding(28)
        .background(Color(red: 0.968, green: 0.968, blue: 0.974))

        let hosting = NSHostingView(rootView: preview)
        hosting.frame = NSRect(x: 0, y: 0, width: 740, height: 420)
        hosting.layoutSubtreeIfNeeded()
        // Wait briefly for async thumbnail load inside card.
        try await Task.sleep(for: .milliseconds(150))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            XCTFail("Failed to allocate bitmap rep for Library card snapshot")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let pngData = rep.representation(using: .png, properties: [:])
        XCTAssertNotNil(pngData)
        XCTAssertGreaterThan(pngData?.count ?? 0, 100)
    }

    func testAllModelSFSymbolNamesExistInSystemSymbolSet() {
        let symbols: [(String, String)] =
            PDFMarkupKind.allCases.map { ("PDFMarkupKind.\($0.rawValue)", $0.systemImage) } +
            PDFDisplayLayout.allCases.map { ("PDFDisplayLayout.\($0.rawValue)", $0.systemImage) } +
            PDFPaperTheme.allCases.map { ("PDFPaperTheme.\($0.rawValue)", $0.systemImage) } +
            LibraryFilter.allCases.map { ("LibraryFilter.\($0.rawValue)", $0.systemImage) } +
            LibraryViewMode.allCases.map { ("LibraryViewMode.\($0.rawValue)", $0.systemImage) }

        for (label, symbolName) in symbols {
            XCTAssertFalse(symbolName.isEmpty, "\(label) must not return an empty SF Symbol name")
            XCTAssertNotNil(
                NSImage(systemSymbolName: symbolName, accessibilityDescription: nil),
                "\(label) returned invalid SF Symbol name '\(symbolName)'"
            )
        }
    }

    private func makeSamplePDF(at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(mediaBox)

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 22),
            .foregroundColor: NSColor.black
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.darkGray
        ]

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        NSString(string: "Agentic Bug Reproduction for\nEffective Automated Program Repair")
            .draw(in: CGRect(x: 64, y: 650, width: 467, height: 110), withAttributes: titleAttrs)
        NSString(string: "ABSTRACT\nBug reports often lack sufficient detail for developers to reproduce and fix the underlying defects. Bug Reproduction Tests (BRTs) fail when the bug is present and pass when it has been resolved.")
            .draw(in: CGRect(x: 64, y: 420, width: 467, height: 200), withAttributes: bodyAttrs)
        NSGraphicsContext.restoreGraphicsState()

        ctx.endPDFPage()
        ctx.closePDF()
    }
}
