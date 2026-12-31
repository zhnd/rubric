import CoreGraphics
import CryptoKit
import Foundation
import Observation
import OSLog
import SwiftData
import Translation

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
    private var claimedJobID: UUID?

    var activeTranslationJobID: UUID? {
        activeJobID
    }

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
        claimedJobID = nil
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
              claimedJobID != jobID,
              needsPrimaryTranslation || needsContextTranslation else {
            return nil
        }
        claimedJobID = jobID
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
        claimedJobID = nil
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
