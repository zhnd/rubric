import Foundation
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct RubricExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .pdf] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ReaderExportRequest {
    let document: RubricExportDocument
    let contentType: UTType
    let defaultFilename: String
    let successStatusMessage: String
}

@MainActor
enum ReaderExportService {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderExportService")

    static func makeMarkdownExportRequest(
        record: DocumentRecord,
        annotationController: PDFAnnotationController
    ) -> ReaderExportRequest {
        let markdown = ReadingNotesMarkdownExporter.export(
            title: record.title,
            author: record.author,
            items: annotationController.items
        )
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        return ReaderExportRequest(
            document: RubricExportDocument(data: Data(markdown.utf8)),
            contentType: markdownType,
            defaultFilename: "\(sanitizedFilename(record.title))-notes.md",
            successStatusMessage: "已导出 Markdown 读书笔记"
        )
    }

    static func makeAnnotatedPDFExportRequest(
        record: DocumentRecord,
        annotationController: PDFAnnotationController
    ) -> Result<ReaderExportRequest, Error> {
        do {
            let data = try annotationController.makeAnnotatedPDFExportData()
            return .success(
                ReaderExportRequest(
                    document: RubricExportDocument(data: data),
                    contentType: .pdf,
                    defaultFilename: "\(sanitizedFilename(record.title))-annotated.pdf",
                    successStatusMessage: "已导出带批注 PDF 副本"
                )
            )
        } catch {
            logger.error("Annotated PDF preparation failed: \(error.localizedDescription, privacy: .public)")
            return .failure(error)
        }
    }

    static func relocateMissingDocument(
        record: DocumentRecord,
        to url: URL,
        modelContext: ModelContext
    ) -> Result<Bool, Error> {
        do {
            _ = try DocumentImporter.relocateDocument(record, to: url, modelContext: modelContext)
            return .success(true)
        } catch {
            return .failure(error)
        }
    }

    static func sanitizedFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-"))
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: trimSet)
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
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        bookmark.title = trimmed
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
