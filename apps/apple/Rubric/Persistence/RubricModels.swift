import Foundation
import OSLog
import SwiftData

@Model
final class DocumentRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var author: String
    var fileURLString: String
    var bookmarkData: Data
    @Attribute(.unique) var fileHash: String
    var pageCount: Int
    var lastPageIndex: Int
    var lastScaleFactor: Double
    var lastOpenedAt: Date
    var a2aContextId: String?

    init(
        id: UUID = UUID(),
        title: String,
        author: String = "",
        fileURLString: String,
        bookmarkData: Data,
        fileHash: String,
        pageCount: Int,
        lastPageIndex: Int = 0,
        lastScaleFactor: Double = 1.0,
        lastOpenedAt: Date = .now,
        a2aContextId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.fileURLString = fileURLString
        self.bookmarkData = bookmarkData
        self.fileHash = fileHash
        self.pageCount = pageCount
        self.lastPageIndex = lastPageIndex
        self.lastScaleFactor = lastScaleFactor
        self.lastOpenedAt = lastOpenedAt
        self.a2aContextId = a2aContextId
    }
}

@Model
final class BookmarkRecord {
    @Attribute(.unique) var id: UUID
    var documentId: UUID
    var pageIndex: Int
    var title: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        documentId: UUID,
        pageIndex: Int,
        title: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.documentId = documentId
        self.pageIndex = pageIndex
        self.title = title
        self.createdAt = createdAt
    }
}

@Model
final class AnnotationRecord {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "AnnotationRecord")

    @Attribute(.unique) var id: UUID
    var documentId: UUID
    var pageIndex: Int
    var rectsJSON: String
    var selectedText: String
    var colorHex: String
    var note: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        documentId: UUID,
        pageIndex: Int,
        rectsJSON: String,
        selectedText: String,
        colorHex: String = "#FACC15",
        note: String = "",
        createdAt: Date = .now
    ) {
        self.id = id
        self.documentId = documentId
        self.pageIndex = pageIndex
        self.rectsJSON = rectsJSON
        self.selectedText = selectedText
        self.colorHex = colorHex
        self.note = note
        self.createdAt = createdAt
    }

    var decodedRects: [[Double]] {
        guard let data = rectsJSON.data(using: .utf8) else {
            Self.logger.warning("Failed converting AnnotationRecord rectsJSON to UTF-8 data")
            return []
        }
        do {
            return try JSONDecoder().decode([[Double]].self, from: data)
        } catch {
            Self.logger.warning("Failed decoding AnnotationRecord rectsJSON: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    static func encodeRects(_ rects: [[Double]]) throws -> String {
        let data = try JSONEncoder().encode(rects)
        guard let string = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return string
    }
}

@Model
final class TranslationCache {
    @Attribute(.unique) var hashKey: String
    var sourceText: String
    var translatedText: String
    var sourceLang: String
    var targetLang: String
    var updatedAt: Date

    init(
        hashKey: String,
        sourceText: String,
        translatedText: String,
        sourceLang: String,
        targetLang: String,
        updatedAt: Date = .now
    ) {
        self.hashKey = hashKey
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.updatedAt = updatedAt
    }
}

/// Persisted remote/local A2A endpoint configuration (reserved in schema for Phase 3 remote A2A nodes).
@Model
final class AgentEndpoint {
    @Attribute(.unique) var id: String
    var name: String
    var kind: String
    var baseURL: String?
    var agyModel: String?
    var agyEffort: String?
    var isDefault: Bool

    init(
        id: String,
        name: String,
        kind: String,
        baseURL: String? = nil,
        agyModel: String? = nil,
        agyEffort: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL
        self.agyModel = agyModel
        self.agyEffort = agyEffort
        self.isDefault = isDefault
    }
}
