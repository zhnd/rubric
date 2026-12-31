import CryptoKit
import Foundation
import OSLog
import PDFKit
import SwiftData

enum DocumentImportError: LocalizedError, Sendable {
    case invalidFileURL(URL)
    case fileNotFound(String)
    case unreadablePDF(String)
    case emptyDocument(String)
    case fileMissing(lastKnownPath: String)
    case duplicateDocument(existingTitle: String)
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFileURL(let url):
            return "Invalid file URL: \(url.absoluteString)"
        case .fileNotFound(let path):
            return "PDF file not found at \(path)"
        case .unreadablePDF(let path):
            return "Unable to open PDF document at \(path)"
        case .emptyDocument(let path):
            return "PDF document contains zero pages: \(path)"
        case .fileMissing(let lastKnownPath):
            return "Original PDF file could not be found (\(lastKnownPath)). Please relocate it."
        case .duplicateDocument(let existingTitle):
            return "所选 PDF 已存在于文库中（\(existingTitle)），无需重复重新定位。"
        case .persistenceFailed(let message):
            return "Failed to save document metadata: \(message)"
        }
    }
}

private struct PreparedPDFImportMetadata: Sendable {
    let standardizedURL: URL
    let bookmarkData: Data
    let fileHash: String
    let pageCount: Int
    let title: String
    let author: String
}

@MainActor
struct DocumentImporter {
    nonisolated private static let logger = Logger(subsystem: "dev.rubric.app", category: "DocumentImporter")

    static func importDocument(from url: URL, modelContext: ModelContext) throws -> DocumentRecord {
        let prepared = try prepareImportMetadata(from: url)
        return try upsertDocumentRecord(from: prepared, modelContext: modelContext)
    }

    static func importDocumentAsync(from url: URL, modelContext: ModelContext) async throws -> DocumentRecord {
        let prepared = try await Task.detached(priority: .userInitiated) {
            try Self.prepareImportMetadata(from: url)
        }.value
        return try upsertDocumentRecord(from: prepared, modelContext: modelContext)
    }

    private nonisolated static func prepareImportMetadata(from url: URL) throws -> PreparedPDFImportMetadata {
        guard url.isFileURL else {
            throw DocumentImportError.invalidFileURL(url)
        }
        let standardizedURL = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardizedURL.path) else {
            throw DocumentImportError.fileNotFound(standardizedURL.path)
        }

        let pdfDocument = PDFDocument(url: standardizedURL)
        guard let pdfDocument else {
            throw DocumentImportError.unreadablePDF(standardizedURL.path)
        }
        guard pdfDocument.pageCount > 0 else {
            throw DocumentImportError.emptyDocument(standardizedURL.path)
        }

        let hash = try computeSHA256(for: standardizedURL)
        let bookmark = try standardizedURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )

        let attrs = pdfDocument.documentAttributes
        let rawTitle = (attrs?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false)
            ? (rawTitle ?? standardizedURL.deletingPathExtension().lastPathComponent)
            : standardizedURL.deletingPathExtension().lastPathComponent
        let author = (attrs?[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return PreparedPDFImportMetadata(
            standardizedURL: standardizedURL,
            bookmarkData: bookmark,
            fileHash: hash,
            pageCount: pdfDocument.pageCount,
            title: title,
            author: author
        )
    }

    private static func upsertDocumentRecord(
        from prepared: PreparedPDFImportMetadata,
        modelContext: ModelContext
    ) throws -> DocumentRecord {
        let hash = prepared.fileHash
        let existingDescriptor = FetchDescriptor<DocumentRecord>(
            predicate: #Predicate { $0.fileHash == hash }
        )
        let existingRecords = try modelContext.fetch(existingDescriptor)
        if let existing = existingRecords.first {
            existing.fileURLString = prepared.standardizedURL.absoluteString
            existing.bookmarkData = prepared.bookmarkData
            existing.pageCount = prepared.pageCount
            existing.lastOpenedAt = .now
            try modelContext.save()
            logger.info("Updated existing DocumentRecord \(existing.id.uuidString, privacy: .public)")
            return existing
        }

        let record = DocumentRecord(
            title: prepared.title,
            author: prepared.author,
            fileURLString: prepared.standardizedURL.absoluteString,
            bookmarkData: prepared.bookmarkData,
            fileHash: prepared.fileHash,
            pageCount: prepared.pageCount,
            lastPageIndex: 0,
            lastScaleFactor: 1.0,
            lastOpenedAt: .now,
            a2aContextId: nil
        )
        modelContext.insert(record)
        try modelContext.save()
        logger.info("Imported new DocumentRecord \(record.id.uuidString, privacy: .public) pages=\(prepared.pageCount)")
        return record
    }

    static func resolveURL(
        for record: DocumentRecord,
        modelContext: ModelContext
    ) -> Result<URL, DocumentImportError> {
        var isStale = false
        do {
            let resolved = try URL(
                resolvingBookmarkData: record.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ).standardizedFileURL

            if FileManager.default.fileExists(atPath: resolved.path) {
                if isStale || resolved.absoluteString != record.fileURLString {
                    do {
                        record.bookmarkData = try resolved.bookmarkData(
                            options: [],
                            includingResourceValuesForKeys: nil,
                            relativeTo: nil
                        )
                        record.fileURLString = resolved.absoluteString
                        try modelContext.save()
                        logger.info("Refreshed stale bookmark for document \(record.id.uuidString, privacy: .public)")
                    } catch {
                        logger.error("Failed to refresh stale bookmark: \(error.localizedDescription, privacy: .public)")
                    }
                }
                return .success(resolved)
            }
        } catch {
            logger.warning("Bookmark resolution failed for \(record.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        if let fallbackURL = URL(string: record.fileURLString)?.standardizedFileURL,
           fallbackURL.isFileURL,
           FileManager.default.fileExists(atPath: fallbackURL.path) {
            do {
                record.bookmarkData = try fallbackURL.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try modelContext.save()
            } catch {
                logger.error("Failed to recreate bookmark from fallback URL: \(error.localizedDescription, privacy: .public)")
            }
            return .success(fallbackURL)
        }

        let displayPath = URL(string: record.fileURLString)?.path ?? record.fileURLString
        return .failure(.fileMissing(lastKnownPath: displayPath))
    }

    static func relocateDocument(
        _ record: DocumentRecord,
        to newURL: URL,
        modelContext: ModelContext
    ) throws -> URL {
        guard newURL.isFileURL else {
            throw DocumentImportError.invalidFileURL(newURL)
        }
        let standardizedURL = newURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardizedURL.path) else {
            throw DocumentImportError.fileNotFound(standardizedURL.path)
        }
        guard let pdfDoc = PDFDocument(url: standardizedURL), pdfDoc.pageCount > 0 else {
            throw DocumentImportError.unreadablePDF(standardizedURL.path)
        }

        let newHash = try computeSHA256(for: standardizedURL)
        let currentRecordID = record.id
        let collisionDescriptor = FetchDescriptor<DocumentRecord>(
            predicate: #Predicate { $0.fileHash == newHash && $0.id != currentRecordID }
        )
        if let existing = try modelContext.fetch(collisionDescriptor).first {
            throw DocumentImportError.duplicateDocument(existingTitle: existing.title)
        }

        let bookmark = try standardizedURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        record.fileURLString = standardizedURL.absoluteString
        record.bookmarkData = bookmark
        record.pageCount = pdfDoc.pageCount
        record.fileHash = newHash
        try modelContext.save()
        logger.info("Relocated DocumentRecord \(record.id.uuidString, privacy: .public) to \(standardizedURL.path, privacy: .public)")
        return standardizedURL
    }

    nonisolated static func computeSHA256(for url: URL) throws -> String {
        try FileHashing.computeSHA256(for: url)
    }
}
