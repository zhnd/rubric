import Foundation
import Observation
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
        guard let data = rectsJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([[Double]].self, from: data) else {
            return []
        }
        return decoded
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

enum RubricSettingsKeys {
    static let agyBinaryPath = "rubric.agyBinaryPath"
    static let agyModel = "rubric.agyModel"
    static let agyEffort = "rubric.agyEffort"
    static let useNoServer = "rubric.useNoServer"
    static let targetLanguage = "rubric.targetLanguage"
    static let paperTheme = "rubric.paperTheme"
    static let displayLayout = "rubric.displayLayout"
    static let displaysAsBook = "rubric.displaysAsBook"
    static let markupKind = "rubric.markupKind"
    static let markupColor = "rubric.markupColor"
}

@Observable
@MainActor
final class RubricSettingsStore {
    static let shared = RubricSettingsStore()

    @ObservationIgnored
    private let userDefaults: UserDefaults

    var agyBinaryPath: String {
        didSet { userDefaults.set(agyBinaryPath, forKey: RubricSettingsKeys.agyBinaryPath) }
    }

    var agyModel: String {
        didSet { userDefaults.set(agyModel, forKey: RubricSettingsKeys.agyModel) }
    }

    var agyEffort: String {
        didSet { userDefaults.set(agyEffort, forKey: RubricSettingsKeys.agyEffort) }
    }

    var useNoServer: Bool {
        didSet { userDefaults.set(useNoServer, forKey: RubricSettingsKeys.useNoServer) }
    }

    var targetLanguageIdentifier: String {
        didSet { userDefaults.set(targetLanguageIdentifier, forKey: RubricSettingsKeys.targetLanguage) }
    }

    var paperThemeRaw: String {
        didSet { userDefaults.set(paperThemeRaw, forKey: RubricSettingsKeys.paperTheme) }
    }

    var displayLayoutRaw: String {
        didSet { userDefaults.set(displayLayoutRaw, forKey: RubricSettingsKeys.displayLayout) }
    }

    var displaysAsBook: Bool {
        didSet { userDefaults.set(displaysAsBook, forKey: RubricSettingsKeys.displaysAsBook) }
    }

    var preferredMarkupKindRaw: String {
        didSet { userDefaults.set(preferredMarkupKindRaw, forKey: RubricSettingsKeys.markupKind) }
    }

    var preferredMarkupColorRaw: String {
        didSet { userDefaults.set(preferredMarkupColorRaw, forKey: RubricSettingsKeys.markupColor) }
    }

    var paperTheme: PDFPaperTheme {
        get { PDFPaperTheme(rawValue: paperThemeRaw) ?? .original }
        set { paperThemeRaw = newValue.rawValue }
    }

    var displayLayout: PDFDisplayLayout {
        get { PDFDisplayLayout(rawValue: displayLayoutRaw) ?? .singlePageContinuous }
        set { displayLayoutRaw = newValue.rawValue }
    }

    var preferredMarkupKind: PDFMarkupKind {
        get { PDFMarkupKind(rawValue: preferredMarkupKindRaw) ?? .highlight }
        set { preferredMarkupKindRaw = newValue.rawValue }
    }

    var preferredMarkupColor: PDFMarkupColor {
        get { PDFMarkupColor(rawValue: preferredMarkupColorRaw) ?? .yellow }
        set { preferredMarkupColorRaw = newValue.rawValue }
    }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let storedPath = userDefaults.string(forKey: RubricSettingsKeys.agyBinaryPath)
        self.agyBinaryPath = (storedPath?.isEmpty == false) ? (storedPath ?? "/opt/homebrew/bin/agy") : "/opt/homebrew/bin/agy"
        self.agyModel = userDefaults.string(forKey: RubricSettingsKeys.agyModel) ?? ""
        self.agyEffort = userDefaults.string(forKey: RubricSettingsKeys.agyEffort) ?? ""
        self.useNoServer = userDefaults.bool(forKey: RubricSettingsKeys.useNoServer)
        let storedLang = userDefaults.string(forKey: RubricSettingsKeys.targetLanguage)
        self.targetLanguageIdentifier = (storedLang?.isEmpty == false) ? (storedLang ?? "zh-Hans") : "zh-Hans"
        self.paperThemeRaw = userDefaults.string(forKey: RubricSettingsKeys.paperTheme) ?? PDFPaperTheme.original.rawValue
        self.displayLayoutRaw = userDefaults.string(forKey: RubricSettingsKeys.displayLayout) ?? PDFDisplayLayout.singlePageContinuous.rawValue
        self.displaysAsBook = userDefaults.bool(forKey: RubricSettingsKeys.displaysAsBook)
        self.preferredMarkupKindRaw = userDefaults.string(forKey: RubricSettingsKeys.markupKind) ?? PDFMarkupKind.highlight.rawValue
        self.preferredMarkupColorRaw = userDefaults.string(forKey: RubricSettingsKeys.markupColor) ?? PDFMarkupColor.yellow.rawValue
    }

    func makeLocalAgyConfig() -> LocalAgyConfig {
        LocalAgyConfig(
            binaryPath: agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "/opt/homebrew/bin/agy"
                : agyBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines),
            model: agyModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : agyModel.trimmingCharacters(in: .whitespacesAndNewlines),
            effort: agyEffort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : agyEffort.trimmingCharacters(in: .whitespacesAndNewlines),
            useNoServer: useNoServer
        )
    }
}
