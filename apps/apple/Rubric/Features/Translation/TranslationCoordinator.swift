import CoreGraphics
import CryptoKit
import Foundation
import NaturalLanguage
import Observation
import OSLog
import SwiftData
import Translation

enum TranslationLanguageDetector {
    private static let supportedLatinLanguages: Set<String> = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl", "tr", "vi", "id"
    ]

    nonisolated static func resolveLanguagePair(
        text: String,
        contextSentence: String?,
        pageSampleText: String?,
        preferredTargetIdentifier: String
    ) -> (source: Locale.Language, target: Locale.Language) {
        let sourceIdentifier = detectSourceLanguageIdentifier(
            text: text,
            contextSentence: contextSentence,
            pageSampleText: pageSampleText
        )

        let normalizedTarget = preferredTargetIdentifier.isEmpty ? "zh-Hans" : preferredTargetIdentifier
        let resolvedTargetIdentifier: String
        if isSameBaseLanguage(sourceIdentifier, normalizedTarget) {
            resolvedTargetIdentifier = sourceIdentifier.hasPrefix("en") ? "zh-Hans" : "en"
        } else {
            resolvedTargetIdentifier = normalizedTarget
        }

        return (
            source: Locale.Language(identifier: sourceIdentifier),
            target: Locale.Language(identifier: resolvedTargetIdentifier)
        )
    }

    nonisolated static func detectSourceLanguageIdentifier(
        text: String,
        contextSentence: String?,
        pageSampleText: String?
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }

        // 1. Deterministic script check on the selected text itself (handles CJK / Japanese / Korean / Cyrillic immediately).
        if let scriptLang = detectNonLatinScriptLanguage(in: trimmed) {
            return scriptLang
        }

        // 2. For Latin-script text, pick the richest available sample so single words (e.g. "Agentic", "reproduction")
        // aren't misclassified as Romanian/French and never trigger Apple's "Choose Language" modal sheet.
        let sample: String
        if trimmed.count >= 40 {
            sample = trimmed
        } else if let context = contextSentence?.trimmingCharacters(in: .whitespacesAndNewlines),
                  context.count >= 24 {
            sample = context
        } else if let pageSample = pageSampleText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  pageSample.count >= 24 {
            sample = String(pageSample.prefix(600))
        } else {
            sample = trimmed
        }

        if sample.count >= 24 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(sample)
            let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
            if let best = hypotheses.max(by: { $0.value < $1.value }) {
                let raw = normalizeLanguageCode(best.key.rawValue)
                if raw == "en" {
                    return "en"
                }
                if supportedLatinLanguages.contains(raw), best.value >= 0.72 {
                    return raw
                }
            }
        }

        return "en"
    }

    private nonisolated static func detectNonLatinScriptLanguage(in text: String) -> String? {
        var hasHan = false
        var hasKana = false
        var hasHangul = false
        var hasCyrillic = false
        var hasArabic = false

        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF:
                hasKana = true
            case 0xAC00...0xD7AF, 0x1100...0x11FF:
                hasHangul = true
            case 0x4E00...0x9FFF, 0x3400...0x4DBF:
                hasHan = true
            case 0x0400...0x04FF:
                hasCyrillic = true
            case 0x0600...0x06FF:
                hasArabic = true
            default:
                break
            }
        }

        if hasKana { return "ja" }
        if hasHangul { return "ko" }
        if hasHan {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if recognizer.dominantLanguage == .traditionalChinese {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        if hasCyrillic { return "ru" }
        if hasArabic { return "ar" }
        return nil
    }

    private nonisolated static func normalizeLanguageCode(_ raw: String) -> String {
        if raw.lowercased().hasPrefix("zh-hant") || raw.lowercased().hasPrefix("zh_hant") {
            return "zh-Hant"
        }
        if raw.lowercased().hasPrefix("zh") {
            return "zh-Hans"
        }
        return raw.split(separator: "-").first.map(String.init)?.lowercased() ?? "en"
    }

    private nonisolated static func isSameBaseLanguage(_ lhs: String, _ rhs: String) -> Bool {
        let lBase = lhs.split(separator: "-").first?.lowercased() ?? lhs.lowercased()
        let rBase = rhs.split(separator: "-").first?.lowercased() ?? rhs.lowercased()
        return lBase == rBase
    }
}

enum TranslationTrigger: Equatable, Sendable {
    case manualBar
    case ctrlMouse
    case dictionaryOnly
}

struct TranslationRequestSnapshot: Equatable, Sendable {
    let sourceText: String
    let page: Int
    let rects: [[Double]]
    let anchorRect: CGRect
    let isShortTerm: Bool
    let contextSentence: String?
    let pageSampleText: String?
    let trigger: TranslationTrigger
}

enum TranslationPanelMode: Equatable, Sendable {
    case hidden
    case active(request: TranslationRequestSnapshot, dictionaryEntry: DictionaryEntry?)
}

enum TranslationPhase: Equatable, Sendable {
    case idle
    case loading
    case translated(text: String, detectedSourceLanguage: String?, fromCache: Bool)
    case failed(message: String)
}

struct CachedTranslationEntry: Equatable, Sendable {
    let sourceText: String
    let translatedText: String
    let sourceLang: String
    let targetLang: String
}

@MainActor
protocol TranslationCacheStoring: AnyObject {
    func lookup(hashKey: String) -> CachedTranslationEntry?
    func store(hashKey: String, entry: CachedTranslationEntry)
}

@MainActor
final class SwiftDataTranslationCacheStore: TranslationCacheStoring {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "SwiftDataTranslationCacheStore")
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func lookup(hashKey: String) -> CachedTranslationEntry? {
        do {
            let descriptor = FetchDescriptor<TranslationCache>(
                predicate: #Predicate { $0.hashKey == hashKey }
            )
            guard let record = try modelContext.fetch(descriptor).first else {
                return nil
            }
            return CachedTranslationEntry(
                sourceText: record.sourceText,
                translatedText: record.translatedText,
                sourceLang: record.sourceLang,
                targetLang: record.targetLang
            )
        } catch {
            Self.logger.error("Failed to query TranslationCache: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func store(hashKey: String, entry: CachedTranslationEntry) {
        if lookup(hashKey: hashKey) != nil {
            return
        }
        let record = TranslationCache(
            hashKey: hashKey,
            sourceText: entry.sourceText,
            translatedText: entry.translatedText,
            sourceLang: entry.sourceLang,
            targetLang: entry.targetLang,
            updatedAt: .now
        )
        modelContext.insert(record)
        do {
            try modelContext.save()
        } catch {
            Self.logger.error("Failed to persist TranslationCache: \(error.localizedDescription, privacy: .public)")
        }
    }
}

@Observable
@MainActor
final class TranslationCoordinator {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "TranslationCoordinator")

    var panelMode: TranslationPanelMode = .hidden
    var phase: TranslationPhase = .idle
    var contextTranslation: String?
    var isContextTranslating: Bool = false
    var targetLanguageIdentifier: String = "zh-Hans"
    var configuration: TranslationSession.Configuration?

    private var activeJobID: UUID?
    private var activeSourceText: String = ""
    private var activeContextSentence: String?
    private var activeTargetLanguage: String = "zh-Hans"
    private var activeHashKey: String = ""
    private var activeContextHashKey: String?
    private var activeCacheStore: (any TranslationCacheStoring)?
    private var needsPrimaryTranslation: Bool = false
    private var needsContextTranslation: Bool = false

    var isPresented: Bool {
        panelMode != .hidden
    }

    var activeRequest: TranslationRequestSnapshot? {
        if case .active(let request, _) = panelMode {
            return request
        }
        return nil
    }

    func showDictionaryLookup(
        for selection: PDFSelectionContext,
        dictionaryService: any DictionaryLookupServing,
        targetLanguageIdentifier: String = "zh-Hans",
        modelContext: ModelContext? = nil
    ) {
        let cacheStore = modelContext.map(SwiftDataTranslationCacheStore.init(modelContext:))
        showDictionaryLookup(
            for: selection,
            dictionaryService: dictionaryService,
            targetLanguageIdentifier: targetLanguageIdentifier,
            cacheStore: cacheStore
        )
    }

    func showDictionaryLookup(
        for selection: PDFSelectionContext,
        dictionaryService: any DictionaryLookupServing,
        targetLanguageIdentifier: String = "zh-Hans",
        cacheStore: (any TranslationCacheStoring)?
    ) {
        let normalized = selection.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }

        let entry = dictionaryService.lookup(text: normalized)
        let snapshot = TranslationRequestSnapshot(
            sourceText: normalized,
            page: selection.page,
            rects: selection.pageRects,
            anchorRect: selection.viewAnchorRect,
            isShortTerm: true,
            contextSentence: selection.contextSentence,
            pageSampleText: selection.pageSampleText,
            trigger: .dictionaryOnly
        )

        self.targetLanguageIdentifier = targetLanguageIdentifier.isEmpty ? "zh-Hans" : targetLanguageIdentifier
        panelMode = .active(request: snapshot, dictionaryEntry: entry)
        contextTranslation = nil
        isContextTranslating = false

        // Also run quick translation alongside dictionary so the user gets both concise translation + full Oxford definitions.
        if let cacheStore {
            startTranslationPipeline(
                for: snapshot,
                targetLanguageIdentifier: self.targetLanguageIdentifier,
                cacheStore: cacheStore
            )
        } else {
            clearPendingJob()
            phase = .idle
        }
    }

    func translateSelection(
        _ selection: PDFSelectionContext,
        targetLanguageIdentifier: String,
        modelContext: ModelContext,
        dictionaryService: (any DictionaryLookupServing)? = nil,
        trigger: TranslationTrigger = .manualBar
    ) {
        translateSelection(
            selection,
            targetLanguageIdentifier: targetLanguageIdentifier,
            cacheStore: SwiftDataTranslationCacheStore(modelContext: modelContext),
            dictionaryService: dictionaryService,
            trigger: trigger
        )
    }

    func translateSelection(
        _ selection: PDFSelectionContext,
        targetLanguageIdentifier: String,
        cacheStore: any TranslationCacheStoring,
        dictionaryService: (any DictionaryLookupServing)? = nil,
        trigger: TranslationTrigger = .manualBar
    ) {
        let normalized = selection.cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            clearPendingJob()
            phase = .failed(message: "未选中有效文本。")
            return
        }

        // Avoid redundant flicker when Ctrl+Hover stays on the exact same word & location.
        if trigger == .ctrlMouse,
           let current = activeRequest,
           current.sourceText == normalized,
           current.page == selection.page,
           abs(current.anchorRect.midX - selection.viewAnchorRect.midX) < 6,
           abs(current.anchorRect.midY - selection.viewAnchorRect.midY) < 6 {
            return
        }

        let targetLang = targetLanguageIdentifier.isEmpty ? "zh-Hans" : targetLanguageIdentifier
        self.targetLanguageIdentifier = targetLang

        let dictionaryEntry: DictionaryEntry? = selection.isShortTerm
            ? dictionaryService?.lookup(text: normalized)
            : nil

        let contextSentence = sanitizedContextSentence(selection.contextSentence, sourceText: normalized)
        let snapshot = TranslationRequestSnapshot(
            sourceText: normalized,
            page: selection.page,
            rects: selection.pageRects,
            anchorRect: selection.viewAnchorRect,
            isShortTerm: selection.isShortTerm,
            contextSentence: contextSentence,
            pageSampleText: selection.pageSampleText,
            trigger: trigger
        )

        panelMode = .active(request: snapshot, dictionaryEntry: dictionaryEntry)
        startTranslationPipeline(for: snapshot, targetLanguageIdentifier: targetLang, cacheStore: cacheStore)
    }

    private func startTranslationPipeline(
        for snapshot: TranslationRequestSnapshot,
        targetLanguageIdentifier: String,
        cacheStore: any TranslationCacheStoring
    ) {
        let pair = TranslationLanguageDetector.resolveLanguagePair(
            text: snapshot.sourceText,
            contextSentence: snapshot.contextSentence,
            pageSampleText: snapshot.pageSampleText,
            preferredTargetIdentifier: targetLanguageIdentifier
        )
        let sourceLangId = pair.source.minimalIdentifier
        let targetLangId = pair.target.minimalIdentifier
        self.targetLanguageIdentifier = targetLangId

        let primaryHash = Self.cacheKey(
            sourceText: snapshot.sourceText,
            sourceLang: sourceLangId,
            targetLang: targetLangId
        )

        let cachedPrimary = cacheStore.lookup(hashKey: primaryHash)

        let contextSentence = snapshot.isShortTerm ? snapshot.contextSentence : nil
        let contextHash: String? = contextSentence.map {
            Self.cacheKey(sourceText: $0, sourceLang: sourceLangId, targetLang: targetLangId)
        }
        let cachedContext = contextHash.flatMap { cacheStore.lookup(hashKey: $0) }

        if let cachedPrimary {
            phase = .translated(
                text: cachedPrimary.translatedText,
                detectedSourceLanguage: cachedPrimary.sourceLang == "auto" ? sourceLangId : cachedPrimary.sourceLang,
                fromCache: true
            )
        } else {
            phase = .loading
        }

        if let cachedContext {
            contextTranslation = cachedContext.translatedText
            isContextTranslating = false
        } else {
            contextTranslation = nil
            isContextTranslating = (contextSentence != nil)
        }

        let needPrimary = (cachedPrimary == nil)
        let needContext = (contextSentence != nil && cachedContext == nil)

        guard needPrimary || needContext else {
            clearPendingJob()
            return
        }

        activeJobID = UUID()
        activeSourceText = snapshot.sourceText
        activeContextSentence = contextSentence
        activeTargetLanguage = targetLangId
        activeHashKey = primaryHash
        activeContextHashKey = contextHash
        activeCacheStore = cacheStore
        needsPrimaryTranslation = needPrimary
        needsContextTranslation = needContext

        // Always pass an explicit non-nil `source` language so macOS Translation never pops up
        // the modal "The language could not be automatically detected" sheet for short words.
        if configuration == nil || configuration?.source != pair.source || configuration?.target != pair.target {
            configuration = TranslationSession.Configuration(source: pair.source, target: pair.target)
        } else {
            configuration?.invalidate()
        }
    }

    struct PendingTranslationJob: Sendable {
        let jobID: UUID
        let sourceText: String
        let hashKey: String
        let needsPrimary: Bool
        let contextSentence: String?
        let contextHashKey: String?
        let needsContext: Bool
        let targetLanguage: String
    }

    func claimPendingJob() -> PendingTranslationJob? {
        guard let jobID = activeJobID,
              needsPrimaryTranslation || needsContextTranslation else {
            return nil
        }
        return PendingTranslationJob(
            jobID: jobID,
            sourceText: activeSourceText,
            hashKey: activeHashKey,
            needsPrimary: needsPrimaryTranslation,
            contextSentence: activeContextSentence,
            contextHashKey: activeContextHashKey,
            needsContext: needsContextTranslation,
            targetLanguage: activeTargetLanguage
        )
    }

    func completePrimary(
        _ job: PendingTranslationJob,
        translatedText: String,
        detectedSourceLanguage: String
    ) {
        persistCache(
            hashKey: job.hashKey,
            sourceText: job.sourceText,
            translatedText: translatedText,
            sourceLang: detectedSourceLanguage,
            targetLang: job.targetLanguage
        )

        guard activeJobID == job.jobID else { return }
        needsPrimaryTranslation = false
        phase = .translated(
            text: translatedText,
            detectedSourceLanguage: detectedSourceLanguage,
            fromCache: false
        )
    }

    func completeContext(
        _ job: PendingTranslationJob,
        translatedText: String,
        detectedSourceLanguage: String
    ) {
        if let contextSentence = job.contextSentence, let contextHashKey = job.contextHashKey {
            persistCache(
                hashKey: contextHashKey,
                sourceText: contextSentence,
                translatedText: translatedText,
                sourceLang: detectedSourceLanguage,
                targetLang: job.targetLanguage
            )
        }

        guard activeJobID == job.jobID else { return }
        needsContextTranslation = false
        contextTranslation = translatedText
        isContextTranslating = false
    }

    func failContext(_ job: PendingTranslationJob) {
        guard activeJobID == job.jobID else { return }
        needsContextTranslation = false
        isContextTranslating = false
    }

    func failJob(_ job: PendingTranslationJob, error: any Error) {
        guard activeJobID == job.jobID else { return }
        needsPrimaryTranslation = false
        needsContextTranslation = false
        isContextTranslating = false

        switch error {
        case TranslationError.unsupportedSourceLanguage:
            phase = .failed(message: "系统翻译暂不支持当前源语言，建议使用 AI 学术精译。")
        case TranslationError.unsupportedTargetLanguage:
            phase = .failed(message: "系统翻译暂不支持目标语言（\(job.targetLanguage)），建议使用 AI 学术精译。")
        case TranslationError.unsupportedLanguagePairing:
            phase = .failed(message: "当前语言对暂不支持离线互译，请检查系统语言包或改用 AI 精译。")
        case TranslationError.unableToIdentifyLanguage:
            phase = .failed(message: "无法自动识别语言（可能包含过多公式或符号），建议使用 AI 精译。")
        case TranslationError.nothingToTranslate:
            phase = .failed(message: "选区内容无需翻译。")
        case TranslationError.internalError:
            phase = .failed(message: "系统翻译暂不可用（请确认已下载对应语言包），或改用 AI 精译。")
        default:
            Self.logger.error("Translation failed: \(error.localizedDescription, privacy: .public)")
            phase = .failed(message: error.localizedDescription)
        }
    }

    nonisolated static func makeTranslationAction(
        coordinator: TranslationCoordinator
    ) -> (TranslationSession) async -> Void {
        return { session in
            guard let job = await coordinator.claimPendingJob() else { return }
            if job.needsPrimary {
                do {
                    let response = try await session.translate(job.sourceText)
                    await coordinator.completePrimary(
                        job,
                        translatedText: response.targetText,
                        detectedSourceLanguage: response.sourceLanguage.maximalIdentifier
                    )
                } catch {
                    await coordinator.failJob(job, error: error)
                    return
                }
            }

            if job.needsContext, let contextSentence = job.contextSentence {
                do {
                    let contextResponse = try await session.translate(contextSentence)
                    await coordinator.completeContext(
                        job,
                        translatedText: contextResponse.targetText,
                        detectedSourceLanguage: contextResponse.sourceLanguage.maximalIdentifier
                    )
                } catch {
                    await coordinator.failContext(job)
                }
            }
        }
    }

    func dismiss() {
        panelMode = .hidden
        phase = .idle
        contextTranslation = nil
        isContextTranslating = false
        clearPendingJob()
    }

    private func clearPendingJob() {
        activeJobID = nil
        activeSourceText = ""
        activeContextSentence = nil
        activeHashKey = ""
        activeContextHashKey = nil
        activeCacheStore = nil
        needsPrimaryTranslation = false
        needsContextTranslation = false
    }

    private func persistCache(
        hashKey: String,
        sourceText: String,
        translatedText: String,
        sourceLang: String,
        targetLang: String
    ) {
        activeCacheStore?.store(
            hashKey: hashKey,
            entry: CachedTranslationEntry(
                sourceText: sourceText,
                translatedText: translatedText,
                sourceLang: sourceLang,
                targetLang: targetLang
            )
        )
    }

    private func sanitizedContextSentence(_ candidate: String?, sourceText: String) -> String? {
        guard let candidate else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count > sourceText.count + 4,
              trimmed.count <= 320 else {
            return nil
        }
        return trimmed
    }

    nonisolated static func cacheKey(
        sourceText: String,
        sourceLang: String,
        targetLang: String
    ) -> String {
        let normalized = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = "\(sourceLang)|\(targetLang)|\(normalized)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
