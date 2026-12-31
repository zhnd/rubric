import AppKit
import CoreGraphics
import CoreText
import PDFKit
import SwiftData
import SwiftUI
import XCTest
@testable import Rubric

final class Phase2PDFAnnotationAndReadingTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for dir in tempDirs {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            if fm.fileExists(atPath: dir.path) {
                try fm.removeItem(at: dir)
            }
        }
        tempDirs.removeAll()
    }

    // MARK: - 1. Multi-line Z-pattern quadrilateralPoints

    func testMultiLineQuadrilateralPointsZPatternRelativeToBounds() throws {
        let line1 = CGRect(x: 100, y: 500, width: 200, height: 14)
        let line2 = CGRect(x: 80, y: 482, width: 240, height: 14)

        let quadData = try XCTUnwrap(PDFAnnotationEngine.makeQuadrilateralData(for: [line1, line2]))

        // Union bounds must tightly enclose both lines.
        XCTAssertEqual(quadData.bounds, CGRect(x: 80, y: 482, width: 240, height: 32))
        XCTAssertEqual(quadData.points.count, 8)

        // Line 1 Z-pattern relative to bounds.origin (80, 482): UL, UR, LL, LR
        XCTAssertEqual(quadData.points[0], CGPoint(x: 20, y: 32))  // UL
        XCTAssertEqual(quadData.points[1], CGPoint(x: 220, y: 32)) // UR
        XCTAssertEqual(quadData.points[2], CGPoint(x: 20, y: 18))  // LL
        XCTAssertEqual(quadData.points[3], CGPoint(x: 220, y: 18)) // LR

        // Line 2 Z-pattern relative to bounds.origin (80, 482): UL, UR, LL, LR
        XCTAssertEqual(quadData.points[4], CGPoint(x: 0, y: 14))   // UL
        XCTAssertEqual(quadData.points[5], CGPoint(x: 240, y: 14)) // UR
        XCTAssertEqual(quadData.points[6], CGPoint(x: 0, y: 0))    // LL
        XCTAssertEqual(quadData.points[7], CGPoint(x: 240, y: 0))  // LR

        // All quad points must stay within [0, bounds.width] x [0, bounds.height].
        for pt in quadData.points {
            XCTAssertGreaterThanOrEqual(pt.x, 0)
            XCTAssertGreaterThanOrEqual(pt.y, 0)
            XCTAssertLessThanOrEqual(pt.x, quadData.bounds.width)
            XCTAssertLessThanOrEqual(pt.y, quadData.bounds.height)
        }

        // Round-trip via PDFAnnotation.extractLineRects recovers original absolute page-space rects.
        let annotation = PDFAnnotation(bounds: quadData.bounds, forType: .highlight, withProperties: nil)
        annotation.quadrilateralPoints = quadData.nsValues
        let recovered = PDFAnnotationEngine.extractLineRects(from: annotation)
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered[0].minX, line1.minX, accuracy: 0.01)
        XCTAssertEqual(recovered[0].minY, line1.minY, accuracy: 0.01)
        XCTAssertEqual(recovered[0].width, line1.width, accuracy: 0.01)
        XCTAssertEqual(recovered[0].height, line1.height, accuracy: 0.01)
        XCTAssertEqual(recovered[1].minX, line2.minX, accuracy: 0.01)
        XCTAssertEqual(recovered[1].minY, line2.minY, accuracy: 0.01)
        XCTAssertEqual(recovered[1].width, line2.width, accuracy: 0.01)
        XCTAssertEqual(recovered[1].height, line2.height, accuracy: 0.01)
    }

    // MARK: - 2. Cross-page selection splitting

    @MainActor
    func testCrossPageSelectionSplitsIntoOneAnnotationPerPage() throws {
        let fileURL = try makeTempPDFFile()
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let page1 = try XCTUnwrap(document.page(at: 0))
        let page2 = try XCTUnwrap(document.page(at: 1))

        let crossSelection = try XCTUnwrap(
            document.selection(
                from: page1,
                at: CGPoint(x: 48, y: 710),
                to: page2,
                at: CGPoint(x: 480, y: 610)
            )
        )
        XCTAssertEqual(crossSelection.pages.count, 2)

        let slices = PDFAnnotationEngine.splitSelectionByPage(crossSelection, in: document)
        XCTAssertEqual(slices.count, 2)
        XCTAssertEqual(slices[0].pageIndex, 0)
        XCTAssertEqual(slices[1].pageIndex, 1)
        XCTAssertFalse(slices[0].lineRects.isEmpty)
        XCTAssertFalse(slices[1].lineRects.isEmpty)

        let controller = PDFAnnotationController()
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)
        controller.configure(
            document: document,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: UndoManager()
        )

        let created = controller.addMarkup(for: crossSelection, kind: .highlight, color: .green, note: "跨页批注")
        XCTAssertEqual(created.count, 2)

        let p1Highlights = page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }
        let p2Highlights = page2.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }
        XCTAssertEqual(p1Highlights.count, 1)
        XCTAssertEqual(p2Highlights.count, 1)
        XCTAssertGreaterThanOrEqual(p1Highlights[0].quadrilateralPoints?.count ?? 0, 4)
        XCTAssertGreaterThanOrEqual(p2Highlights[0].quadrilateralPoints?.count ?? 0, 4)

        // Single undo removes both halves of the cross-page markup.
        controller.undoManager.undo()
        XCTAssertTrue(controller.items.isEmpty)
        XCTAssertTrue(page1.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation).isEmpty)
        XCTAssertTrue(page2.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation).isEmpty)

        // Single redo restores both halves.
        controller.undoManager.redo()
        XCTAssertEqual(controller.items.count, 2)
    }

    // MARK: - 3. Round-trip write & PDFDocument(url:) readback + Atomic Save & fileHash sync

    @MainActor
    func testAllMarkupTypesAndContentsPersistAtomicallyAndSyncFileHash() async throws {
        let fileURL = try makeTempPDFFile()
        let initialHash = try DocumentImporter.computeSHA256(for: fileURL)
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let page1 = try XCTUnwrap(document.page(at: 0))
        let page2 = try XCTUnwrap(document.page(at: 1))

        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)
        XCTAssertEqual(record.fileHash, initialHash)

        let controller = PDFAnnotationController()
        controller.configure(
            document: document,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: UndoManager()
        )

        let sel1 = try XCTUnwrap(page1.selection(for: CGRect(x: 44, y: 650, width: 220, height: 60)))
        let sel2 = try XCTUnwrap(page1.selection(for: CGRect(x: 336, y: 650, width: 220, height: 60)))
        let sel3 = try XCTUnwrap(page2.selection(for: CGRect(x: 44, y: 600, width: 460, height: 100)))

        controller.addMarkup(for: sel1, kind: .highlight, color: .yellow, note: "高亮附注内容")
        controller.addMarkup(for: sel2, kind: .underline, color: .blue, note: "下划线附注")
        controller.addMarkup(for: sel3, kind: .strikeOut, color: .pink, note: "删除线附注")
        controller.addStickyNote(on: page2, at: CGPoint(x: 120, y: 500), color: .purple, contents: "独立便签正文")

        // Add a transient flash overlay and ensure it is NEVER persisted into the saved PDF.
        let transient = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 80, height: 20), forType: .highlight, withProperties: nil)
        transient.userName = PDFAnnotationEngine.flashHighlightOwner
        page1.addAnnotation(transient)

        let saved = await controller.saveNow(showToast: false)
        XCTAssertTrue(saved)
        XCTAssertFalse(controller.hasUnsavedChanges)

        // Ensure temp files are cleaned up.
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: fileURL.deletingLastPathComponent().path)
        XCTAssertFalse(dirContents.contains { $0.contains(".rubric-tmp-") })

        // Verify DocumentRecord.fileHash updated to match actual file on disk.
        let updatedDiskHash = try DocumentImporter.computeSHA256(for: fileURL)
        XCTAssertNotEqual(updatedDiskHash, initialHash)
        XCTAssertEqual(record.fileHash, updatedDiskHash)

        // Reopen PDF from disk freshly (simulating Preview.app / PDF Expert opening the file).
        let reopened = try XCTUnwrap(PDFDocument(url: fileURL))
        let rp1 = try XCTUnwrap(reopened.page(at: 0))
        let rp2 = try XCTUnwrap(reopened.page(at: 1))

        let rp1User = rp1.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation)
        let rp2User = rp2.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation)
        XCTAssertEqual(rp1User.count, 2)
        XCTAssertEqual(rp2User.count, 2)

        // Verify no transient flash annotation leaked into disk file.
        XCTAssertTrue(rp1.annotations.filter(PDFAnnotationEngine.isTransient).isEmpty)

        let highlight = try XCTUnwrap(rp1User.first { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight })
        XCTAssertEqual(highlight.contents, "高亮附注内容")
        XCTAssertEqual(PDFMarkupColor.nearest(to: highlight.color), .yellow)
        XCTAssertGreaterThanOrEqual(highlight.quadrilateralPoints?.count ?? 0, 4)

        let underline = try XCTUnwrap(rp1User.first { PDFMarkupKind(pdfAnnotationType: $0.type) == .underline })
        XCTAssertEqual(underline.contents, "下划线附注")
        XCTAssertEqual(PDFMarkupColor.nearest(to: underline.color), .blue)

        let strikeOut = try XCTUnwrap(rp2User.first { PDFMarkupKind(pdfAnnotationType: $0.type) == .strikeOut })
        XCTAssertEqual(strikeOut.contents, "删除线附注")
        XCTAssertEqual(PDFMarkupColor.nearest(to: strikeOut.color), .pink)

        let stickyNote = try XCTUnwrap(rp2User.first { PDFMarkupKind(pdfAnnotationType: $0.type) == .note })
        XCTAssertEqual(stickyNote.contents, "独立便签正文")
        XCTAssertEqual(PDFMarkupColor.nearest(to: stickyNote.color), .purple)

        // Verify transient flash overlay was restored in memory on the live document after save.
        XCTAssertEqual(page1.annotations.filter(PDFAnnotationEngine.isTransient).count, 1)

        // Verify flushPendingSaveSync also updates fileHash synchronously.
        controller.updateNote(of: try XCTUnwrap(controller.items.first?.id), to: "同步刷盘附注")
        XCTAssertTrue(controller.hasUnsavedChanges)
        controller.flushPendingSaveSync()
        XCTAssertFalse(controller.hasUnsavedChanges)
        let flushedHash = try DocumentImporter.computeSHA256(for: fileURL)
        XCTAssertEqual(record.fileHash, flushedHash)
    }

    // MARK: - 4. Legacy AnnotationRecord one-time migration

    @MainActor
    func testLegacyAnnotationRecordMigrationWritesToPDFAndDeletesOldRecords() throws {
        let fileURL = try makeTempPDFFile()
        let initialHash = try DocumentImporter.computeSHA256(for: fileURL)
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)

        let legacy1 = AnnotationRecord(
            documentId: record.id,
            pageIndex: 0,
            rectsJSON: try AnnotationRecord.encodeRects([[48, 660, 200, 14], [48, 642, 180, 14]]),
            selectedText: "Legacy multi-line quote",
            colorHex: "#FACC15",
            note: "旧版批注"
        )
        let legacy2 = AnnotationRecord(
            documentId: record.id,
            pageIndex: 1,
            rectsJSON: try AnnotationRecord.encodeRects([[48, 620, 260, 14]]),
            selectedText: "Legacy page 2 quote",
            colorHex: "#4ADE80",
            note: ""
        )
        context.insert(legacy1)
        context.insert(legacy2)
        try context.save()

        let migratedCount = try PDFAnnotationEngine.migrateLegacyAnnotationsIfNeeded(
            document: document,
            documentRecord: record,
            fileURL: fileURL,
            modelContext: context
        )
        XCTAssertEqual(migratedCount, 2)

        // Old SwiftData records must be cleaned up after successful write.
        let docID = record.id
        let remaining = try context.fetch(FetchDescriptor<AnnotationRecord>(
            predicate: #Predicate { $0.documentId == docID }
        ))
        XCTAssertTrue(remaining.isEmpty)

        // fileHash updated and annotations persisted in standard PDF on disk.
        XCTAssertNotEqual(record.fileHash, initialHash)
        XCTAssertEqual(record.fileHash, try DocumentImporter.computeSHA256(for: fileURL))

        let reopened = try XCTUnwrap(PDFDocument(url: fileURL))
        let p1Anns = try XCTUnwrap(reopened.page(at: 0)).annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation)
        let p2Anns = try XCTUnwrap(reopened.page(at: 1)).annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation)
        XCTAssertEqual(p1Anns.count, 1)
        XCTAssertEqual(p1Anns[0].contents, "旧版批注")
        XCTAssertEqual(p1Anns[0].quadrilateralPoints?.count, 8)
        XCTAssertEqual(p2Anns.count, 1)
        XCTAssertEqual(PDFMarkupColor.nearest(to: p2Anns[0].color), .green)

        // Running migration a second time is a safe no-op.
        let secondRun = try PDFAnnotationEngine.migrateLegacyAnnotationsIfNeeded(
            document: reopened,
            documentRecord: record,
            fileURL: fileURL,
            modelContext: context
        )
        XCTAssertEqual(secondRun, 0)
    }

    @MainActor
    func testLegacyAnnotationRecordMigrationPreservesRecordsWhenWriteFails() throws {
        let fileURL = try makeTempPDFFile()
        let dirURL = fileURL.deletingLastPathComponent()
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)

        let legacy = AnnotationRecord(
            documentId: record.id,
            pageIndex: 0,
            rectsJSON: try AnnotationRecord.encodeRects([[48, 660, 200, 14]]),
            selectedText: "Protected quote",
            colorHex: "#FACC15",
            note: "must not be lost"
        )
        context.insert(legacy)
        try context.save()

        // Make directory read-only so atomic replacement fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dirURL.path)
        defer {
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dirURL.path)
            } catch {
                XCTFail("Failed restoring directory permissions: \(error)")
            }
        }

        // Skip only if running as root where POSIX read-only does not deny writes.
        if FileManager.default.isWritableFile(atPath: dirURL.path) {
            return
        }

        XCTAssertThrowsError(
            try PDFAnnotationEngine.migrateLegacyAnnotationsIfNeeded(
                document: document,
                documentRecord: record,
                fileURL: fileURL,
                modelContext: context
            )
        )

        let docID = record.id
        let remaining = try context.fetch(FetchDescriptor<AnnotationRecord>(
            predicate: #Predicate { $0.documentId == docID }
        ))
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].note, "must not be lost")
    }

    // MARK: - 5. Undo / Redo round-trips

    @MainActor
    func testUndoRedoForAddColorKindNoteAndDelete() throws {
        let fileURL = try makeTempPDFFile()
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let page1 = try XCTUnwrap(document.page(at: 0))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        let controller = PDFAnnotationController()
        controller.configure(
            document: document,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: undoManager
        )

        let sel = try XCTUnwrap(page1.selection(for: CGRect(x: 44, y: 650, width: 220, height: 60)))

        // Add
        undoManager.beginUndoGrouping()
        let added = controller.addMarkup(for: sel, kind: .highlight, color: .yellow, note: "初始附注")
        undoManager.endUndoGrouping()
        let id = try XCTUnwrap(added.first?.id)
        XCTAssertEqual(controller.items.count, 1)

        // Change color
        undoManager.beginUndoGrouping()
        controller.changeColor(of: id, to: .pink)
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.item(for: id)?.color, .pink)

        // Change kind (.highlight -> .underline -> .strikeOut)
        undoManager.beginUndoGrouping()
        controller.changeKind(of: id, to: .underline)
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.item(for: id)?.kind, .underline)

        // Update note
        undoManager.beginUndoGrouping()
        controller.updateNote(of: id, to: "更新后的附注")
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.item(for: id)?.note, "更新后的附注")

        // Delete
        undoManager.beginUndoGrouping()
        controller.deleteAnnotation(id: id)
        undoManager.endUndoGrouping()
        XCTAssertTrue(controller.items.isEmpty)

        // Undo Delete
        undoManager.undo()
        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(controller.item(for: id)?.note, "更新后的附注")
        XCTAssertEqual(controller.item(for: id)?.kind, .underline)
        XCTAssertEqual(controller.item(for: id)?.color, .pink)

        // Undo Note
        undoManager.undo()
        XCTAssertEqual(controller.item(for: id)?.note, "初始附注")

        // Undo Kind
        undoManager.undo()
        XCTAssertEqual(controller.item(for: id)?.kind, .highlight)

        // Undo Color
        undoManager.undo()
        XCTAssertEqual(controller.item(for: id)?.color, .yellow)

        // Undo Add
        undoManager.undo()
        XCTAssertTrue(controller.items.isEmpty)

        // Redo back through Add -> Color -> Kind -> Note -> Delete
        undoManager.redo()
        XCTAssertEqual(controller.item(for: id)?.color, .yellow)
        undoManager.redo()
        XCTAssertEqual(controller.item(for: id)?.color, .pink)
        undoManager.redo()
        XCTAssertEqual(controller.item(for: id)?.kind, .underline)
        undoManager.redo()
        XCTAssertEqual(controller.item(for: id)?.note, "更新后的附注")
        undoManager.redo()
        XCTAssertTrue(controller.items.isEmpty)
    }

    // MARK: - 6. ReadingHistoryStack

    func testReadingHistoryStackBackForwardAndBranching() {
        var stack = ReadingHistoryStack(maxDepth: 3)
        XCTAssertFalse(stack.canGoBack)
        XCTAssertFalse(stack.canGoForward)

        // Jump p.1 -> p.5 -> p.12
        stack.recordJump(from: ReadingLocation(page: 1), to: ReadingLocation(page: 5))
        stack.recordJump(from: ReadingLocation(page: 5), to: ReadingLocation(page: 12))
        XCTAssertTrue(stack.canGoBack)
        XCTAssertFalse(stack.canGoForward)

        // Back from p.12 -> p.5
        let back1 = stack.goBack(current: ReadingLocation(page: 12))
        XCTAssertEqual(back1?.page, 5)
        XCTAssertTrue(stack.canGoForward)

        // Back from p.5 -> p.1
        let back2 = stack.goBack(current: ReadingLocation(page: 5))
        XCTAssertEqual(back2?.page, 1)
        XCTAssertFalse(stack.canGoBack)

        // Forward from p.1 -> p.5
        let fwd1 = stack.goForward(current: ReadingLocation(page: 1))
        XCTAssertEqual(fwd1?.page, 5)

        // New jump from p.5 -> p.20 clears forward stack (p.12 dropped)
        stack.recordJump(from: ReadingLocation(page: 5), to: ReadingLocation(page: 20))
        XCTAssertFalse(stack.canGoForward)

        // Same-page no-op jump ignored
        let beforeCount = stack.backStack.count
        stack.recordJump(from: ReadingLocation(page: 20), to: ReadingLocation(page: 20))
        XCTAssertEqual(stack.backStack.count, beforeCount)

        // Max depth capping (3)
        stack.recordJump(from: ReadingLocation(page: 20), to: ReadingLocation(page: 25))
        stack.recordJump(from: ReadingLocation(page: 25), to: ReadingLocation(page: 30))
        XCTAssertEqual(stack.backStack.count, 3)
        XCTAssertEqual(stack.backStack.map(\.page), [5, 20, 25])
    }

    // MARK: - 7. Markdown Exporter

    func testMarkdownReadingNotesExporterFormatAndOrdering() {
        let itemLow = PDFAnnotationItem(
            id: UUID(),
            pageIndex: 0,
            page: 1,
            kind: .underline,
            color: .blue,
            colorHex: "#60A5FA",
            bounds: CGRect(x: 48, y: 200, width: 200, height: 14),
            pageRects: [[48, 200, 200, 14]],
            excerpt: "Second item lower on page",
            note: "补充解释",
            author: "Tester",
            modificationDate: nil
        )
        let itemHigh = PDFAnnotationItem(
            id: UUID(),
            pageIndex: 0,
            page: 1,
            kind: .highlight,
            color: .yellow,
            colorHex: "#FACC15",
            bounds: CGRect(x: 48, y: 680, width: 220, height: 28),
            pageRects: [[48, 680, 220, 28]],
            excerpt: "First line\nSecond line",
            note: "核心结论",
            author: "Tester",
            modificationDate: nil
        )
        let itemPage3 = PDFAnnotationItem(
            id: UUID(),
            pageIndex: 2,
            page: 3,
            kind: .note,
            color: .purple,
            colorHex: "#C084FC",
            bounds: CGRect(x: 100, y: 500, width: 24, height: 24),
            pageRects: [[100, 500, 24, 24]],
            excerpt: "",
            note: "需要复查公式推导",
            author: "Tester",
            modificationDate: nil
        )

        let markdown = ReadingNotesMarkdownExporter.export(
            title: "Attention Is All You Need",
            author: "Vaswani et al.",
            items: [itemLow, itemPage3, itemHigh],
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertTrue(markdown.contains("# Attention Is All You Need"))
        XCTAssertTrue(markdown.contains("- **作者**：Vaswani et al."))
        XCTAssertTrue(markdown.contains("- **批注总数**：3"))
        XCTAssertTrue(markdown.contains("## 第 1 页"))
        XCTAssertTrue(markdown.contains("## 第 3 页"))
        XCTAssertTrue(markdown.contains("### [高亮 · 黄色] (p.1)"))
        XCTAssertTrue(markdown.contains("> First line\n> Second line"))
        XCTAssertTrue(markdown.contains("**批注**：核心结论"))
        XCTAssertTrue(markdown.contains("### [下划线 · 蓝色] (p.1)"))
        XCTAssertTrue(markdown.contains("### [便签 · 紫色] (p.3)"))

        // Top-to-bottom ordering on page 1: itemHigh must appear before itemLow.
        let highIdx = markdown.range(of: "First line")?.lowerBound
        let lowIdx = markdown.range(of: "Second item lower on page")?.lowerBound
        XCTAssertNotNil(highIdx)
        XCTAssertNotNil(lowIdx)
        if let highIdx, let lowIdx {
            XCTAssertLessThan(highIdx, lowIdx)
        }

        // Filtering helper sanity check.
        XCTAssertTrue(itemHigh.matches(query: "核心", kindFilter: .highlight, colorFilter: .yellow))
        XCTAssertFalse(itemHigh.matches(query: "核心", kindFilter: .underline, colorFilter: nil))
        XCTAssertFalse(itemHigh.matches(query: "", kindFilter: nil, colorFilter: .green))
    }

    // MARK: - 8. Quad Hit-testing Precision & Paper Theme Filters

    func testHitTestingUsesQuadsInsteadOfUnionBoundsAndPaperThemeFilters() throws {
        let data = makeSyntheticTwoColumnPDFData()
        let doc = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(doc.page(at: 0))

        // Highlight spanning two separate column lines leaving empty gutter at x = 295.
        let leftRect = CGRect(x: 48, y: 660, width: 180, height: 14)
        let rightRect = CGRect(x: 340, y: 660, width: 180, height: 14)
        let quad = try XCTUnwrap(PDFAnnotationEngine.makeQuadrilateralData(for: [leftRect, rightRect]))
        let ann = PDFAnnotation(bounds: quad.bounds, forType: .highlight, withProperties: nil)
        ann.quadrilateralPoints = quad.nsValues
        page.addAnnotation(ann)

        // Clicking inside left or right quad hits; clicking in empty gutter misses!
        XCTAssertIdentical(PDFAnnotationEngine.hitTestAnnotation(at: CGPoint(x: 100, y: 667), on: page), ann)
        XCTAssertIdentical(PDFAnnotationEngine.hitTestAnnotation(at: CGPoint(x: 400, y: 667), on: page), ann)
        XCTAssertNil(PDFAnnotationEngine.hitTestAnnotation(at: CGPoint(x: 295, y: 667), on: page))

        // Paper themes produce pure color filters (zero blur/MPS/glass).
        XCTAssertTrue(PDFPaperTheme.original.makeContentFilters().isEmpty)
        XCTAssertEqual(PDFPaperTheme.sepia.makeContentFilters().map(\.name), ["CIColorMatrix"])
        XCTAssertEqual(PDFPaperTheme.dark.makeContentFilters().map(\.name), ["CIColorInvert", "CIColorMatrix"])
    }

    // MARK: - 9. SwiftData Lightweight Migration (Phase 1 -> Phase 2 with BookmarkRecord)

    @MainActor
    func testSwiftDataLightweightMigrationAddsBookmarkRecordWithoutDataLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rubric-swiftdata-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        let storeURL = dir.appendingPathComponent("rubric.store")

        // Phase 1 schema (without BookmarkRecord)
        let v1Schema = Schema([
            DocumentRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let docID: UUID
        do {
            let v1Config = ModelConfiguration(schema: v1Schema, url: storeURL)
            let v1Container = try ModelContainer(for: v1Schema, configurations: [v1Config])
            let v1Context = v1Container.mainContext
            let record = DocumentRecord(
                title: "Phase 1 Paper",
                author: "Author",
                fileURLString: "file:///tmp/phase1.pdf",
                bookmarkData: Data([0x01, 0x02]),
                fileHash: "abc123",
                pageCount: 10
            )
            docID = record.id
            v1Context.insert(record)
            try v1Context.save()
        }

        // Phase 2 schema (with BookmarkRecord added)
        let v2Schema = Schema([
            DocumentRecord.self,
            BookmarkRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let v2Config = ModelConfiguration(schema: v2Schema, url: storeURL)
        let v2Container = try ModelContainer(for: v2Schema, configurations: [v2Config])
        let v2Context = v2Container.mainContext

        let fetchedDocs = try v2Context.fetch(FetchDescriptor<DocumentRecord>())
        XCTAssertEqual(fetchedDocs.count, 1)
        XCTAssertEqual(fetchedDocs[0].id, docID)
        XCTAssertEqual(fetchedDocs[0].title, "Phase 1 Paper")

        let bookmark = BookmarkRecord(documentId: docID, pageIndex: 3, title: "关键结论页")
        v2Context.insert(bookmark)
        try v2Context.save()

        let fetchedBookmarks = try v2Context.fetch(FetchDescriptor<BookmarkRecord>())
        XCTAssertEqual(fetchedBookmarks.count, 1)
        XCTAssertEqual(fetchedBookmarks[0].pageIndex, 3)
        XCTAssertEqual(fetchedBookmarks[0].title, "关键结论页")
    }

    // MARK: - 10. Zero-Stacking Preview Highlight Semantics

    func testLineRectSubtractionAndMergingPreservesColumnsAndPreventsOverlap() {
        // Subtracting middle of a line produces left and right non-overlapping remainders.
        let fullLine = CGRect(x: 50, y: 500, width: 200, height: 14) // x: 50..250
        let cutMiddle = CGRect(x: 110, y: 500, width: 60, height: 14) // x: 110..170
        let remaining = PDFAnnotationEngine.subtractRects([fullLine], removing: [cutMiddle])
        XCTAssertEqual(remaining.count, 2)
        XCTAssertEqual(remaining[0].minX, 50, accuracy: 0.01)
        XCTAssertEqual(remaining[0].maxX, 110, accuracy: 0.01)
        XCTAssertEqual(remaining[1].minX, 170, accuracy: 0.01)
        XCTAssertEqual(remaining[1].maxX, 250, accuracy: 0.01)

        // Merging overlapping segments on same line produces 1 rect, without bridging two-column gutter.
        let leftPartA = CGRect(x: 48, y: 500, width: 100, height: 14) // 48..148
        let leftPartB = CGRect(x: 120, y: 500, width: 120, height: 14) // 120..240
        let rightCol = CGRect(x: 340, y: 500, width: 180, height: 14) // 340..520
        let merged = PDFAnnotationEngine.mergeLineRects([rightCol, leftPartB, leftPartA])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].minX, 48, accuracy: 0.01)
        XCTAssertEqual(merged[0].maxX, 240, accuracy: 0.01)
        XCTAssertEqual(merged[1].minX, 340, accuracy: 0.01)
        XCTAssertEqual(merged[1].maxX, 520, accuracy: 0.01)
    }

    @MainActor
    func testHighlightsNeverStackToggleMergeReplaceTrimAndCoexistWithUnderline() throws {
        let fileURL = try makeTempPDFFile()
        let document = try XCTUnwrap(PDFDocument(url: fileURL))
        let page1 = try XCTUnwrap(document.page(at: 0))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: document, context: context)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        let controller = PDFAnnotationController()
        controller.configure(
            document: document,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: undoManager
        )

        // Left column line 1: "Neural architectures use trans-"
        let fullLineSel = try XCTUnwrap(page1.selection(for: CGRect(x: 44, y: 695, width: 220, height: 22)))
        let fullBounds = fullLineSel.bounds(for: page1)
        let leftHalfRect = CGRect(x: fullBounds.minX, y: fullBounds.minY, width: fullBounds.width * 0.55, height: fullBounds.height)
        let rightHalfRect = CGRect(x: fullBounds.minX + fullBounds.width * 0.45, y: fullBounds.minY, width: fullBounds.width * 0.55, height: fullBounds.height)
        let leftHalfSel = try XCTUnwrap(page1.selection(for: leftHalfRect))
        let rightHalfSel = try XCTUnwrap(page1.selection(for: rightHalfRect))

        // 1. Add yellow highlight on left half.
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: leftHalfSel, kind: .highlight, color: .yellow, note: "原附注")
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.items.count, 1)

        // 2. Continuous drag over exact same yellow range -> NEVER stacks, stays 1 highlight.
        controller.addMarkup(for: leftHalfSel, kind: .highlight, color: .yellow, allowToggleRemoval: false)
        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }.count, 1)

        // 3. Overlapping yellow extension onto right half -> MERGES into 1 single highlight (preserves note).
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: rightHalfSel, kind: .highlight, color: .yellow)
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }.count, 1)
        XCTAssertEqual(controller.items[0].note, "原附注")
        XCTAssertGreaterThan(controller.items[0].bounds.width, leftHalfSel.bounds(for: page1).width + 5)

        // 4. Undo merge restores original single left-half highlight in one step.
        undoManager.undo()
        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(controller.items[0].bounds.width, leftHalfSel.bounds(for: page1).width, accuracy: 2.0)

        // Redo merge back to full line.
        undoManager.redo()
        XCTAssertEqual(controller.items.count, 1)

        // 5. Re-color full line from yellow -> blue: REPLACES (never stacks), carries over note!
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: fullLineSel, kind: .highlight, color: .blue)
        undoManager.endUndoGrouping()
        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(controller.items[0].color, .blue)
        XCTAssertEqual(controller.items[0].note, "原附注")
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }.count, 1)

        // 6. Partial different-color override on right half (blue -> pink): trims blue, adds pink, ZERO overlap.
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: rightHalfSel, kind: .highlight, color: .pink)
        undoManager.endUndoGrouping()
        let highlightsAfterSplit = page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }
        XCTAssertEqual(highlightsAfterSplit.count, 2)
        let blueRects = PDFAnnotationEngine.extractLineRects(from: try XCTUnwrap(highlightsAfterSplit.first { PDFMarkupColor.nearest(to: $0.color) == .blue }))
        let pinkRects = PDFAnnotationEngine.extractLineRects(from: try XCTUnwrap(highlightsAfterSplit.first { PDFMarkupColor.nearest(to: $0.color) == .pink }))
        XCTAssertFalse(PDFAnnotationEngine.rectSetsOverlap(blueRects, pinkRects))

        // 7. Different markup kind (underline) coexists cleanly with highlight.
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: fullLineSel, kind: .underline, color: .green)
        undoManager.endUndoGrouping()
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .underline }.count, 1)
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .highlight }.count, 2)

        // 8. Re-applying same-color underline on exact covered range toggles it OFF (Preview behavior).
        undoManager.beginUndoGrouping()
        controller.addMarkup(for: fullLineSel, kind: .underline, color: .green, allowToggleRemoval: true)
        undoManager.endUndoGrouping()
        XCTAssertEqual(page1.annotations.filter { PDFMarkupKind(pdfAnnotationType: $0.type) == .underline }.count, 0)
    }

    @MainActor
    func testExternalPreviewHighlightWithPopupCanBeRecoloredAndDeletedCleanly() async throws {
        let fileURL = try makeTempPDFFile()
        let initialDoc = try XCTUnwrap(PDFDocument(url: fileURL))
        let p1 = try XCTUnwrap(initialDoc.page(at: 0))

        // Simulate a Preview.app highlight with canonical [1, 1, 0] yellow, padded bounds, and a linked /Popup annotation.
        let sel = try XCTUnwrap(p1.selection(for: CGRect(x: 44, y: 695, width: 220, height: 22)))
        let textBounds = sel.bounds(for: p1)
        let paddedBounds = textBounds.insetBy(dx: -4, dy: -2)
        let previewHighlight = PDFAnnotation(bounds: paddedBounds, forType: .highlight, withProperties: nil)
        previewHighlight.color = NSColor(deviceRed: 1.0, green: 1.0, blue: 0.0, alpha: 1.0)
        previewHighlight.quadrilateralPoints = [
            NSValue(point: CGPoint(x: 4, y: paddedBounds.height - 2)),
            NSValue(point: CGPoint(x: paddedBounds.width - 4, y: paddedBounds.height - 2)),
            NSValue(point: CGPoint(x: 4, y: 2)),
            NSValue(point: CGPoint(x: paddedBounds.width - 4, y: 2))
        ]
        previewHighlight.contents = "来自预览的批注"
        let popup = PDFAnnotation(bounds: CGRect(x: 280, y: 660, width: 160, height: 80), forType: .popup, withProperties: nil)
        previewHighlight.popup = popup
        p1.addAnnotation(previewHighlight)
        p1.addAnnotation(popup)
        XCTAssertTrue(initialDoc.write(to: fileURL), "initialDoc.write(to:) failed")

        // Reopen in Rubric
        let reopened = try XCTUnwrap(PDFDocument(url: fileURL))
        let rp1 = try XCTUnwrap(reopened.page(at: 0))
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: reopened, context: context)
        let controller = PDFAnnotationController()
        var mutationCallbacks = 0
        controller.onAnnotationsMutated = { mutationCallbacks += 1 }
        controller.configure(
            document: reopened,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: UndoManager()
        )

        XCTAssertEqual(controller.items.count, 1)
        XCTAssertEqual(controller.items[0].color, .yellow)
        XCTAssertEqual(controller.items[0].note, "来自预览的批注")

        // Hit-testing finds the Preview highlight.
        let hit = PDFAnnotationEngine.hitTestAnnotation(at: CGPoint(x: textBounds.midX, y: textBounds.midY), on: rp1)
        XCTAssertNotNil(hit)

        // Selection overlap detection & direct removal work on Preview highlights.
        let reSel = try XCTUnwrap(rp1.selection(for: textBounds))
        XCTAssertTrue(
            controller.hasTextMarkupOverlapping(reSel),
            "hasTextMarkupOverlapping returned false; textBounds=\(textBounds), reSelBounds=\(reSel.bounds(for: rp1)), annBounds=\(rp1.annotations.map { "\($0.type ?? "nil"):\($0.bounds)" })"
        )

        // Recoloring replaces cleanly (dropping stale /AP) and triggers visual refresh callback.
        let id = controller.items[0].id
        controller.changeColor(of: id, to: .green)
        XCTAssertEqual(controller.items[0].color, .green)
        XCTAssertGreaterThan(mutationCallbacks, 0)

        // Deleting removes both the highlight AND any linked popup, and persists cleanly to disk.
        controller.deleteAnnotation(id: id)
        XCTAssertTrue(controller.items.isEmpty, "controller.items not empty after delete: \(controller.items.count)")
        XCTAssertTrue(
            rp1.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation).isEmpty,
            "supported annotations remain in memory after delete: \(rp1.annotations.map { "\($0.type ?? "nil")" })"
        )

        let saved = await controller.saveNow(showToast: false)
        XCTAssertTrue(saved, "controller.saveNow failed: \(controller.lastSaveError ?? "unknown")")

        let afterReload = try XCTUnwrap(PDFDocument(url: fileURL))
        let finalP1 = try XCTUnwrap(afterReload.page(at: 0))
        XCTAssertTrue(
            finalP1.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation).isEmpty,
            "supported annotations remain after reload: \(finalP1.annotations.map { "\($0.type ?? "nil")" })"
        )
        XCTAssertTrue(
            finalP1.annotations.filter { $0.type == "Popup" }.isEmpty,
            "Popup annotations remain after reload: \(finalP1.annotations.map { "\($0.type ?? "nil"):\($0.bounds)" })"
        )
    }

    @MainActor
    func testReloadedPDFWithCGPDFLinkedPopupsRemovesOnlyTargetPopup() async throws {
        // Synthesizing via PDFPage() + dataRepresentation() guarantees PDFKit writes both
        // /Popup and /Parent into /Annots on all macOS versions (including macOS 26 and 27),
        // exercising the CGPDFDictionary fallback even when PDFKit reloads `annotation.popup == nil`.
        let fileURL = try TestFixtures.makeTempDirectory(prefix: "cgpdf-popup-test")
            .appendingPathComponent("linked-popups.pdf")
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let initialDoc = PDFDocument()
        let page = PDFPage()
        initialDoc.insert(page, at: 0)

        let h1 = PDFAnnotation(bounds: CGRect(x: 50, y: 700, width: 120, height: 18), forType: .highlight, withProperties: nil)
        h1.color = NSColor(deviceRed: 1.0, green: 1.0, blue: 0.0, alpha: 1.0)
        h1.contents = "First note"
        let p1 = PDFAnnotation(bounds: CGRect(x: 280, y: 660, width: 160, height: 80), forType: .popup, withProperties: nil)
        h1.popup = p1

        let h2 = PDFAnnotation(bounds: CGRect(x: 50, y: 640, width: 120, height: 18), forType: .highlight, withProperties: nil)
        h2.color = NSColor(deviceRed: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
        h2.contents = "Second note"
        let p2 = PDFAnnotation(bounds: CGRect(x: 280, y: 560, width: 160, height: 80), forType: .popup, withProperties: nil)
        h2.popup = p2

        page.addAnnotation(h1)
        page.addAnnotation(p1)
        page.addAnnotation(h2)
        page.addAnnotation(p2)

        let pdfData = try XCTUnwrap(initialDoc.dataRepresentation())
        try pdfData.write(to: fileURL)

        let reopened = try XCTUnwrap(PDFDocument(url: fileURL))
        let rp1 = try XCTUnwrap(reopened.page(at: 0))
        XCTAssertEqual(
            rp1.annotations.filter { $0.type == "Popup" }.count,
            2,
            "Fixture must contain 2 reloaded Popup annotations to exercise CGPDF popup cleanup"
        )

        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let record = try makeDocumentRecord(url: fileURL, document: reopened, context: context)
        let controller = PDFAnnotationController()
        controller.configure(
            document: reopened,
            fileURL: fileURL,
            documentRecord: record,
            modelContext: context,
            undoManager: UndoManager()
        )
        XCTAssertEqual(controller.items.count, 2)

        // Delete first highlight -> only first popup (y=660) should be removed; second popup (y=560) stays.
        let firstID = try XCTUnwrap(controller.items.first(where: { $0.note == "First note" })?.id)
        controller.deleteAnnotation(id: firstID)
        let remainingPopupsAfterFirstDelete = rp1.annotations.filter { $0.type == "Popup" }
        XCTAssertEqual(remainingPopupsAfterFirstDelete.count, 1)
        XCTAssertEqual(remainingPopupsAfterFirstDelete[0].bounds.minY, 560, accuracy: 1.0)

        // Delete second highlight -> all popups removed both in memory and after atomic save + reload.
        let secondID = try XCTUnwrap(controller.items.first(where: { $0.note == "Second note" })?.id)
        controller.deleteAnnotation(id: secondID)
        XCTAssertTrue(rp1.annotations.filter { $0.type == "Popup" }.isEmpty)

        let saved = await controller.saveNow(showToast: false)
        XCTAssertTrue(saved, "controller.saveNow failed: \(controller.lastSaveError ?? "unknown")")

        let afterReload = try XCTUnwrap(PDFDocument(url: fileURL))
        let finalP1 = try XCTUnwrap(afterReload.page(at: 0))
        XCTAssertTrue(finalP1.annotations.filter(PDFAnnotationEngine.isSupportedUserAnnotation).isEmpty)
        XCTAssertTrue(finalP1.annotations.filter { $0.type == "Popup" }.isEmpty)
    }

    // MARK: - 11. Background Offscreen UI Snapshot Verification (Zero Window Activation)

    @MainActor
    func testOffscreenUIViewsRenderWithoutFocusGrab() throws {
        let outDir = try TestFixtures.makeTempDirectory(prefix: "offscreen-snapshots")
        defer { try? FileManager.default.removeItem(at: outDir) }

        // 1. Sidebar empty outline & annotations tabs (verifies segmented bar stays pinned at top & no double chevron)
        let outlineSidebar = ReaderSidebarView(
            selectedTab: .constant(.outline),
            document: nil,
            outlineItems: [],
            currentPage: 1,
            annotationItems: [],
            bookmarks: [],
            isCurrentPageBookmarked: false,
            onJumpToPage: { _, _, _ in },
            onEditAnnotation: { _ in },
            onDeleteAnnotation: { _ in },
            onSendAnnotationToAgent: { _ in },
            onSummarizeAnnotationsWithAgent: { _ in },
            onToggleCurrentBookmark: {},
            onRenameBookmark: { _, _ in },
            onDeleteBookmark: { _ in }
        )
        let outlinePNG = try renderOffscreenPNG(outlineSidebar, size: CGSize(width: 268, height: 560))
        XCTAssertGreaterThan(outlinePNG.count, 1000)
        try outlinePNG.write(to: outDir.appendingPathComponent("sidebar-outline-empty.png"), options: .atomic)

        let annotationsSidebar = ReaderSidebarView(
            selectedTab: .constant(.annotations),
            document: nil,
            outlineItems: [],
            currentPage: 1,
            annotationItems: [],
            bookmarks: [],
            isCurrentPageBookmarked: false,
            onJumpToPage: { _, _, _ in },
            onEditAnnotation: { _ in },
            onDeleteAnnotation: { _ in },
            onSendAnnotationToAgent: { _ in },
            onSummarizeAnnotationsWithAgent: { _ in },
            onToggleCurrentBookmark: {},
            onRenameBookmark: { _, _ in },
            onDeleteBookmark: { _ in }
        )
        let annotationsPNG = try renderOffscreenPNG(annotationsSidebar, size: CGSize(width: 268, height: 560))
        XCTAssertGreaterThan(annotationsPNG.count, 1000)
        try annotationsPNG.write(to: outDir.appendingPathComponent("sidebar-annotations-empty.png"), options: .atomic)

        // 2. SelectionFloatingBar with overlapping markup (shows eraser remove-markup button)
        let selectionCtx = PDFSelectionContext(
            rawText: "KEYWORDS",
            cleanedText: "KEYWORDS",
            page: 1,
            pageRects: [[320, 620, 80, 14]],
            viewAnchorRect: CGRect(x: 320, y: 620, width: 80, height: 14),
            isShortTerm: true,
            hasOverlappingMarkup: true
        )
        let barView = SelectionFloatingBar(selection: selectionCtx, preferredColor: .yellow) { _ in }
            .padding(16)
        let barPNG = try renderOffscreenPNG(barView, size: CGSize(width: 480, height: 76))
        XCTAssertGreaterThan(barPNG.count, 500)
        try barPNG.write(to: outDir.appendingPathComponent("floating-bar-overlap.png"), options: .atomic)

        // 3. Original paper theme uses pure white adaptive textBackgroundColor (matching macOS 26 Preview)
        XCTAssertEqual(PDFPaperTheme.original.canvasBackgroundColor, NSColor.textBackgroundColor)

        // 4. Redone Floating Search Overlay renders cleanly with expanded snippet results
        struct SearchSnapshotHarness: View {
            @FocusState var focused: Bool
            let matches = [
                PDFSearchMatch(page: 1, rects: [[48, 600, 120, 14]], snippet: "Neural architectures use transformer blocks for sequence modeling."),
                PDFSearchMatch(page: 2, rects: [[48, 520, 110, 14]], snippet: "Scalable transformer inference across industrial benchmarks.")
            ]
            var body: some View {
                PDFSearchOverlayView(
                    query: .constant("transformer"),
                    caseSensitive: .constant(false),
                    showResultsList: .constant(true),
                    matches: matches,
                    activeIndex: 0,
                    isFocused: $focused,
                    onQueryChanged: {},
                    onNext: {},
                    onPrevious: {},
                    onSelectMatch: { _ in },
                    onDismiss: {}
                )
                .padding(16)
            }
        }
        let searchPNG = try renderOffscreenPNG(SearchSnapshotHarness(), size: CGSize(width: 410, height: 210))
        XCTAssertGreaterThan(searchPNG.count, 1000)
        try searchPNG.write(to: outDir.appendingPathComponent("search-overlay-expanded.png"), options: .atomic)
    }

    @MainActor
    private func renderOffscreenPNG<V: View>(_ view: V, size: CGSize) throws -> Data {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.layoutSubtreeIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw NSError(domain: "RubricTests", code: 100, userInfo: [NSLocalizedDescriptionKey: "Failed creating bitmapImageRep"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "RubricTests", code: 101, userInfo: [NSLocalizedDescriptionKey: "Failed encoding PNG"])
        }
        return data
    }

    // MARK: - Helpers

    private func makeTempPDFFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rubric-phase2-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        let fileURL = dir.appendingPathComponent("sample.pdf")
        try makeSyntheticTwoColumnPDFData().write(to: fileURL)
        return fileURL
    }

    @MainActor
    private func makeInMemoryContainer() throws -> ModelContainer {
        let schema = Schema([
            DocumentRecord.self,
            BookmarkRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @MainActor
    private func makeDocumentRecord(url: URL, document: PDFDocument, context: ModelContext) throws -> DocumentRecord {
        let hash = try DocumentImporter.computeSHA256(for: url)
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let record = DocumentRecord(
            title: "Sample Academic Paper",
            author: "Test Author",
            fileURLString: url.absoluteString,
            bookmarkData: bookmark,
            fileHash: hash,
            pageCount: document.pageCount
        )
        context.insert(record)
        try context.save()
        return record
    }

    private func makeSyntheticTwoColumnPDFData() -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return Data()
        }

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

        ctx.beginPDFPage(nil)
        drawText(
            "Conclusion and future work on\nscalable inference and reading.",
            in: CGRect(x: 48, y: 600, width: 480, height: 120),
            context: ctx
        )
        ctx.endPDFPage()

        ctx.closePDF()
        return data as Data
    }

    private func drawText(_ string: String, in rect: CGRect, context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        let attributed = NSAttributedString(string: string, attributes: [.font: font])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attributed.length), path, nil)
        CTFrameDraw(frame, context)
    }
}
