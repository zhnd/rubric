import AppKit
import OSLog
import SwiftData
import UniformTypeIdentifiers

@MainActor
enum ReaderExportService {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderExportService")

    static func exportMarkdownNotes(
        record: DocumentRecord,
        annotationController: PDFAnnotationController
    ) {
        let markdown = ReadingNotesMarkdownExporter.export(
            title: record.title,
            author: record.author,
            items: annotationController.items
        )

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(sanitizedFilename(record.title))-notes.md"
        panel.title = "导出 Markdown 读书笔记"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(markdown.utf8).write(to: url, options: [.atomic])
            annotationController.showTemporaryStatus("已导出 Markdown 读书笔记")
        } catch {
            logger.error("Markdown export failed: \(error.localizedDescription, privacy: .public)")
            annotationController.lastSaveError = "导出 Markdown 失败：\(error.localizedDescription)"
        }
    }

    static func exportAnnotatedPDF(
        record: DocumentRecord,
        annotationController: PDFAnnotationController
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(sanitizedFilename(record.title))-annotated.pdf"
        panel.title = "导出带批注 PDF 副本"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try annotationController.exportAnnotatedPDF(to: url)
        } catch {
            logger.error("Annotated PDF export failed: \(error.localizedDescription, privacy: .public)")
            annotationController.lastSaveError = "导出 PDF 副本失败：\(error.localizedDescription)"
        }
    }

    static func relocateMissingDocument(
        record: DocumentRecord,
        modelContext: ModelContext
    ) -> Result<Bool, Error> {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "重新定位「\(record.title)」"

        guard panel.runModal() == .OK, let url = panel.url else {
            return .success(false)
        }
        do {
            _ = try DocumentImporter.relocateDocument(record, to: url, modelContext: modelContext)
            return .success(true)
        } catch {
            return .failure(error)
        }
    }

    static func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "rubric-document" : cleaned
    }
}

@MainActor
enum ReaderBookmarkService {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderBookmarkService")

    static func loadBookmarks(for documentID: UUID, modelContext: ModelContext) -> [BookmarkRecord] {
        let descriptor = FetchDescriptor<BookmarkRecord>(
            predicate: #Predicate { $0.documentId == documentID },
            sortBy: [SortDescriptor(\BookmarkRecord.pageIndex, order: .forward)]
        )
        do {
            return try modelContext.fetch(descriptor)
        } catch {
            logger.error("Failed fetching bookmarks for \(documentID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Toggles bookmark on the given 0-based page index and returns a user-facing status toast message.
    static func toggleBookmark(
        documentID: UUID,
        pageIndex: Int,
        outlineItems: [OutlineItem],
        bookmarks: inout [BookmarkRecord],
        modelContext: ModelContext
    ) -> String? {
        if let existing = bookmarks.first(where: { $0.pageIndex == pageIndex }) {
            deleteBookmark(existing, bookmarks: &bookmarks, modelContext: modelContext)
            return "已取消第 \(pageIndex + 1) 页书签"
        }

        let defaultTitle = suggestBookmarkTitle(forPageIndex: pageIndex, outlineItems: outlineItems)
        let bookmark = BookmarkRecord(
            documentId: documentID,
            pageIndex: pageIndex,
            title: defaultTitle
        )
        modelContext.insert(bookmark)
        do {
            try modelContext.save()
            bookmarks.append(bookmark)
            bookmarks.sort { $0.pageIndex < $1.pageIndex }
            return "已收藏第 \(pageIndex + 1) 页"
        } catch {
            logger.error("Failed saving bookmark: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func renameBookmark(_ bookmark: BookmarkRecord, to newTitle: String, modelContext: ModelContext) {
        bookmark.title = newTitle
        do {
            try modelContext.save()
        } catch {
            logger.error("Failed renaming bookmark: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func deleteBookmark(
        _ bookmark: BookmarkRecord,
        bookmarks: inout [BookmarkRecord],
        modelContext: ModelContext
    ) {
        modelContext.delete(bookmark)
        do {
            try modelContext.save()
            bookmarks.removeAll { $0.id == bookmark.id }
        } catch {
            logger.error("Failed deleting bookmark: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func suggestBookmarkTitle(forPageIndex pageIndex: Int, outlineItems: [OutlineItem]) -> String {
        let oneBased = pageIndex + 1
        if let outlineMatch = flattenOutline(outlineItems).last(where: { $0.page <= oneBased }) {
            return outlineMatch.title
        }
        return "第 \(oneBased) 页"
    }

    private static func flattenOutline(_ items: [OutlineItem]) -> [OutlineItem] {
        items.flatMap { [$0] + flattenOutline($0.children) }
    }
}
