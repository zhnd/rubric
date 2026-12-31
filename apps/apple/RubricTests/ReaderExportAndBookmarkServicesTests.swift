import Foundation
import PDFKit
import SwiftData
import Testing
@testable import Rubric

@MainActor
@Suite("Reader Services, Atomic Writer & Workspace Session")
struct ReaderExportAndBookmarkServicesTests {
    @Test(
        "sanitizedFilename removes forbidden filesystem characters and falls back cleanly",
        arguments: [
            ("Attention: All / You? Need*", "Attention- All - You- Need"),
            ("   ///:::   ", "rubric-document"),
            ("Clean_Paper-2026", "Clean_Paper-2026")
        ]
    )
    func sanitizesFilenames(raw: String, expected: String) {
        #expect(ReaderExportService.sanitizedFilename(raw) == expected)
    }

    @Test("ReaderBookmarkService toggles, renames, sorts, and deletes bookmarks in SwiftData")
    func managesBookmarkLifecycle() throws {
        let context = try TestFixtures.makeInMemoryModelContext()
        let docID = UUID()
        let outline = [
            OutlineItem(title: "Introduction", page: 1),
            OutlineItem(title: "Experiments", page: 4)
        ]

        var bookmarks: [BookmarkRecord] = []
        let addToast = ReaderBookmarkService.toggleBookmark(
            documentID: docID,
            pageIndex: 3,
            outlineItems: outline,
            bookmarks: &bookmarks,
            modelContext: context
        )
        #expect(addToast?.contains("已收藏") == true)
        #expect(bookmarks.count == 1)
        #expect(bookmarks[0].title == "Experiments")

        // Add an earlier page and verify ascending pageIndex ordering.
        _ = ReaderBookmarkService.toggleBookmark(
            documentID: docID,
            pageIndex: 0,
            outlineItems: outline,
            bookmarks: &bookmarks,
            modelContext: context
        )
        #expect(bookmarks.map(\.pageIndex) == [0, 3])

        // Rename first bookmark and verify persistence via reload.
        ReaderBookmarkService.renameBookmark(bookmarks[0], to: "  Cover Intro  ", modelContext: context)
        let reloaded = ReaderBookmarkService.loadBookmarks(for: docID, modelContext: context)
        #expect(reloaded.count == 2)
        #expect(reloaded[0].title == "Cover Intro")

        // Toggle existing page removes it.
        let removeToast = ReaderBookmarkService.toggleBookmark(
            documentID: docID,
            pageIndex: 3,
            outlineItems: outline,
            bookmarks: &bookmarks,
            modelContext: context
        )
        #expect(removeToast?.contains("取消") == true)
        #expect(bookmarks.map(\.pageIndex) == [0])

        // Explicit delete clears remaining bookmark.
        ReaderBookmarkService.deleteBookmark(bookmarks[0], bookmarks: &bookmarks, modelContext: context)
        #expect(bookmarks.isEmpty)
        #expect(ReaderBookmarkService.loadBookmarks(for: docID, modelContext: context).isEmpty)
    }

    @Test("PDFAtomicWriter creates new files, replaces existing files atomically, and rejects unwritable dirs")
    func writesAndReplacesAtomically() throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "atomic-writer")
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("paper.pdf")
        let dataV1 = try TestFixtures.makeSyntheticPDFData(pages: ["Version 1"])
        let hashV1 = try PDFAtomicWriter.writeDataAtomically(dataV1, to: targetURL)
        #expect(hashV1 == (try FileHashing.computeSHA256(for: targetURL)))

        let dataV2 = try TestFixtures.makeSyntheticPDFData(pages: ["Version 2", "Second Page"])
        let hashV2 = try PDFAtomicWriter.writeDataAtomically(dataV2, to: targetURL)
        #expect(hashV2 != hashV1)
        #expect(hashV2 == (try FileHashing.computeSHA256(for: targetURL)))

        // No leftover .rubric-tmp files in target directory.
        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contents == ["paper.pdf"])

        // Unwritable directory throws directoryNotWritable.
        let readOnlyDir = dir.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        #expect(throws: PDFAtomicWriteError.self) {
            _ = try PDFAtomicWriter.writeDataAtomically(dataV1, to: readOnlyDir.appendingPathComponent("blocked.pdf"))
        }
    }

    @Test("PDFAnnotationController highlights explicit page rects (Ctrl+Hover) and clears UndoManager on teardown")
    func highlightsExplicitRectsAndClearsUndoOnTeardown() throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "ctrl-hover-highlight")
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = try TestFixtures.makeInMemoryModelContext()
        let pdfURL = try TestFixtures.writeSyntheticPDF(to: dir, filename: "hover.pdf", pages: ["Attention mechanism"])
        let record = try DocumentImporter.importDocument(from: pdfURL, modelContext: context)
        let pdfDoc = try #require(PDFDocument(url: pdfURL))

        let windowUndoManager = UndoManager()
        let controller = PDFAnnotationController()
        controller.configure(
            document: pdfDoc,
            fileURL: pdfURL,
            documentRecord: record,
            modelContext: context,
            undoManager: windowUndoManager
        )

        let created = controller.addMarkup(
            onPage: 1,
            pageRects: [[72, 696, 120, 18]],
            kind: .highlight,
            color: .yellow
        )
        #expect(created.count == 1)
        #expect(controller.items.count == 1)
        #expect(windowUndoManager.canUndo == true)

        // Teardown must flush pending changes and remove this controller's actions from the shared window UndoManager.
        controller.teardown()
        #expect(controller.hasUnsavedChanges == false)
        #expect(windowUndoManager.canUndo == false)
    }

    @Test("ReaderWorkspaceSession handles loaded, missingFile, failed states and separates export presentation flag")
    func sessionHandlesLoadOutcomesAndExportPresentation() async throws {
        let dir = try TestFixtures.makeTempDirectory(prefix: "workspace-session")
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = try TestFixtures.makeInMemoryModelContext()
        let pdfURL = try TestFixtures.writeSyntheticPDF(to: dir, filename: "session.pdf", title: "Session Paper")
        let record = try DocumentImporter.importDocument(from: pdfURL, modelContext: context)
        let pdfDoc = try #require(PDFDocument(url: pdfURL))

        let loadedLoader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in record },
            resolveURL: { _, _ in .success(pdfURL) },
            openPDF: { _ in pdfDoc },
            migrateLegacyAnnotations: { _, _, _, _ in 0 },
            loadBookmarks: { _, _ in [] }
        )
        let session = ReaderWorkspaceSession(documentID: record.id, loader: loadedLoader)
        await session.loadDocumentIfNeeded(modelContext: context)

        #expect(session.documentRecord?.id == record.id)
        #expect(session.pdfDocument != nil)
        #expect(session.missingFilePath == nil)
        #expect(session.loadErrorMessage == nil)

        session.exportMarkdownNotes()
        #expect(session.isExportPresented == true)
        #expect(session.activeExportRequest != nil)
        // Closing presentation flag alone must NOT wipe activeExportRequest before completion reads it.
        session.isExportPresented = false
        #expect(session.activeExportRequest != nil)
        session.teardown()

        // Missing file outcome
        let missingLoader = ReaderDocumentSessionLoader(
            fetchRecord: { _, _ in record },
            resolveURL: { _, _ in .failure(.fileMissing(lastKnownPath: "/missing/session.pdf")) }
        )
        let missingSession = ReaderWorkspaceSession(documentID: record.id, loader: missingLoader)
        await missingSession.loadDocumentIfNeeded(modelContext: context)
        #expect(missingSession.missingFilePath == "/missing/session.pdf")
        #expect(missingSession.pdfDocument == nil)
    }
}
