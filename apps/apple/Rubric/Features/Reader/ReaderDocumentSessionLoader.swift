import Foundation
import OSLog
import PDFKit
import SwiftData

struct LoadedReaderDocumentSession {
    let record: DocumentRecord
    let pdfDocument: PDFDocument
    let fileURL: URL
    let bookmarks: [BookmarkRecord]
    let migratedLegacyCount: Int
    let migrationErrorMessage: String?
}

enum ReaderDocumentLoadOutcome {
    case loaded(LoadedReaderDocumentSession)
    case missingFile(record: DocumentRecord, lastKnownPath: String)
    case failed(record: DocumentRecord?, message: String)
}

@MainActor
struct ReaderDocumentSessionLoader {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderDocumentSessionLoader")

    let fetchRecord: @MainActor (UUID, ModelContext) throws -> DocumentRecord?
    let resolveURL: @MainActor (DocumentRecord, ModelContext) -> Result<URL, DocumentImportError>
    let openPDF: @MainActor (URL) -> PDFDocument?
    let migrateLegacyAnnotations: @MainActor (PDFDocument, DocumentRecord, URL, ModelContext) throws -> Int
    let loadBookmarks: @MainActor (UUID, ModelContext) -> [BookmarkRecord]

    init(
        fetchRecord: @escaping @MainActor (UUID, ModelContext) throws -> DocumentRecord? = { id, context in
            let descriptor = FetchDescriptor<DocumentRecord>(predicate: #Predicate { $0.id == id })
            return try context.fetch(descriptor).first
        },
        resolveURL: @escaping @MainActor (DocumentRecord, ModelContext) -> Result<URL, DocumentImportError> = { record, context in
            DocumentImporter.resolveURL(for: record, modelContext: context)
        },
        openPDF: @escaping @MainActor (URL) -> PDFDocument? = { url in
            PDFDocument(url: url)
        },
        migrateLegacyAnnotations: @escaping @MainActor (PDFDocument, DocumentRecord, URL, ModelContext) throws -> Int = { pdfDoc, record, fileURL, context in
            try PDFAnnotationEngine.migrateLegacyAnnotationsIfNeeded(
                document: pdfDoc,
                documentRecord: record,
                fileURL: fileURL,
                modelContext: context
            )
        },
        loadBookmarks: @escaping @MainActor (UUID, ModelContext) -> [BookmarkRecord] = { id, context in
            ReaderBookmarkService.loadBookmarks(for: id, modelContext: context)
        }
    ) {
        self.fetchRecord = fetchRecord
        self.resolveURL = resolveURL
        self.openPDF = openPDF
        self.migrateLegacyAnnotations = migrateLegacyAnnotations
        self.loadBookmarks = loadBookmarks
    }

    static let live = ReaderDocumentSessionLoader()

    func load(documentID: UUID, modelContext: ModelContext) -> ReaderDocumentLoadOutcome {
        let record: DocumentRecord
        do {
            guard let fetched = try fetchRecord(documentID, modelContext) else {
                return .failed(record: nil, message: "文库中找不到该文档记录。")
            }
            record = fetched
        } catch {
            Self.logger.error("Failed fetching DocumentRecord \(documentID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failed(record: nil, message: error.localizedDescription)
        }

        let fileURL: URL
        switch resolveURL(record, modelContext) {
        case .success(let url):
            fileURL = url
        case .failure(let error):
            if case .fileMissing(let lastKnownPath) = error {
                return .missingFile(record: record, lastKnownPath: lastKnownPath)
            }
            return .failed(record: record, message: error.localizedDescription)
        }

        guard let pdfDoc = openPDF(fileURL) else {
            return .failed(record: record, message: "无法解析 PDF 文件：\(fileURL.lastPathComponent)")
        }

        var migratedCount = 0
        var migrationErrorMessage: String?
        do {
            migratedCount = try migrateLegacyAnnotations(pdfDoc, record, fileURL, modelContext)
        } catch {
            Self.logger.error("Legacy annotation migration failed: \(error.localizedDescription, privacy: .public)")
            migrationErrorMessage = "旧版高亮迁移失败：\(error.localizedDescription)"
        }

        let bookmarks = loadBookmarks(documentID, modelContext)
        return .loaded(
            LoadedReaderDocumentSession(
                record: record,
                pdfDocument: pdfDoc,
                fileURL: fileURL,
                bookmarks: bookmarks,
                migratedLegacyCount: migratedCount,
                migrationErrorMessage: migrationErrorMessage
            )
        )
    }
}
