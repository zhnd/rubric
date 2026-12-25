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
        case .persistenceFailed(let message):
            return "Failed to save document metadata: \(message)"
        }
    }
}

@MainActor
struct DocumentImporter {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "DocumentImporter")

    static func importDocument(from url: URL, modelContext: ModelContext) throws -> DocumentRecord {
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

        let existingDescriptor = FetchDescriptor<DocumentRecord>(
            predicate: #Predicate { $0.fileHash == hash }
        )
        let existingRecords = try modelContext.fetch(existingDescriptor)
        if let existing = existingRecords.first {
            existing.fileURLString = standardizedURL.absoluteString
            existing.bookmarkData = bookmark
            existing.pageCount = pdfDocument.pageCount
            existing.lastOpenedAt = .now
            try modelContext.save()
            logger.info("Updated existing DocumentRecord \(existing.id.uuidString, privacy: .public)")
            return existing
        }

        let attrs = pdfDocument.documentAttributes
        let rawTitle = (attrs?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false)
            ? (rawTitle ?? standardizedURL.deletingPathExtension().lastPathComponent)
            : standardizedURL.deletingPathExtension().lastPathComponent
        let author = (attrs?[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let record = DocumentRecord(
            title: title,
            author: author,
            fileURLString: standardizedURL.absoluteString,
            bookmarkData: bookmark,
            fileHash: hash,
            pageCount: pdfDocument.pageCount,
            lastPageIndex: 0,
            lastScaleFactor: 1.0,
            lastOpenedAt: .now,
            a2aContextId: nil
        )
        modelContext.insert(record)
        try modelContext.save()
        logger.info("Imported new DocumentRecord \(record.id.uuidString, privacy: .public) pages=\(pdfDocument.pageCount)")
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

        let bookmark = try standardizedURL.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        record.fileURLString = standardizedURL.absoluteString
        record.bookmarkData = bookmark
        record.pageCount = pdfDoc.pageCount
        record.fileHash = try computeSHA256(for: standardizedURL)
        try modelContext.save()
        logger.info("Relocated DocumentRecord \(record.id.uuidString, privacy: .public) to \(standardizedURL.path, privacy: .public)")
        return standardizedURL
    }

    nonisolated static func computeSHA256(for url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do {
                try handle.close()
            } catch {
                // Closing read-only handle failure is non-fatal after digest calculation.
            }
        }
        var hasher = SHA256()
        let chunkSize = 64 * 1024
        while true {
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
