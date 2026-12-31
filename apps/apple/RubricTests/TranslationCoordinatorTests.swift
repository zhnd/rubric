import CoreGraphics
import Foundation
import Translation
import XCTest
@testable import Rubric

@MainActor
private final class InMemoryTranslationCacheStore: TranslationCacheStoring {
    var storage: [String: CachedTranslationEntry] = [:]
    var lookupCount: Int = 0
    var storeCount: Int = 0

    func lookup(hashKey: String) -> CachedTranslationEntry? {
        lookupCount += 1
        return storage[hashKey]
    }

    func store(hashKey: String, entry: CachedTranslationEntry) {
        storeCount += 1
        storage[hashKey] = entry
    }
}

@MainActor
private final class StubDictionaryLookupService: DictionaryLookupServing {
    var entries: [String: DictionaryEntry] = [:]
    var lookedUpTerms: [String] = []

    func lookup(text: String) -> DictionaryEntry? {
        lookedUpTerms.append(text)
        return entries[text]
    }
}

final class TranslationCoordinatorTests: XCTestCase {
    private func makeSelection(
        text: String,
        page: Int = 1,
        anchor: CGRect = CGRect(x: 100, y: 200, width: 80, height: 18),
        isShortTerm: Bool = false,
        contextSentence: String? = nil,
        pageSampleText: String? = nil
    ) -> PDFSelectionContext {
        PDFSelectionContext(
            rawText: text,
            cleanedText: text,
            page: page,
            pageRects: [[10, 20, 80, 18]],
            viewAnchorRect: anchor,
            isShortTerm: isShortTerm,
            contextSentence: contextSentence,
            pageSampleText: pageSampleText
        )
    }

    func testLanguageDetectorHandlesScriptsAndSameLanguageTargetFlip() {
        // CJK -> flips target to English when preferred target is zh-Hans
        let zhPair = TranslationLanguageDetector.resolveLanguagePair(
            text: "注意力机制是核心",
            contextSentence: nil,
            pageSampleText: nil,
            preferredTargetIdentifier: "zh-Hans"
        )
        XCTAssertTrue(zhPair.source.minimalIdentifier.hasPrefix("zh"))
        XCTAssertEqual(zhPair.target.minimalIdentifier, "en")

        // Japanese Kana & Korean Hangul & Cyrillic & Arabic
        XCTAssertEqual(
            TranslationLanguageDetector.detectSourceLanguageIdentifier(
                text: "トランスフォーマー",
                contextSentence: nil,
                pageSampleText: nil
            ),
            "ja"
        )
        XCTAssertEqual(
            TranslationLanguageDetector.detectSourceLanguageIdentifier(
                text: "어텐션 메커니즘",
                contextSentence: nil,
                pageSampleText: nil
            ),
            "ko"
        )
        XCTAssertEqual(
            TranslationLanguageDetector.detectSourceLanguageIdentifier(
                text: "Трансформер",
                contextSentence: nil,
                pageSampleText: nil
            ),
            "ru"
        )
        XCTAssertEqual(
            TranslationLanguageDetector.detectSourceLanguageIdentifier(
                text: "الانتباه الذاتي",
                contextSentence: nil,
                pageSampleText: nil
            ),
            "ar"
        )

        // English -> English target flips to zh-Hans
        let enFlip = TranslationLanguageDetector.resolveLanguagePair(
            text: "Scaled Dot-Product Attention computes query and key inner products.",
            contextSentence: nil,
            pageSampleText: nil,
            preferredTargetIdentifier: "en"
        )
        XCTAssertEqual(enFlip.source.minimalIdentifier, "en")
        XCTAssertTrue(enFlip.target.minimalIdentifier.hasPrefix("zh"))
    }

    @MainActor
    func testCacheHitServesImmediatelyWithoutSchedulingPendingJob() {
        let cache = InMemoryTranslationCacheStore()
        let coordinator = TranslationCoordinator()
        let sourceText = "Attention mechanisms model global dependencies without recurrence."
        let resolvedPair = TranslationLanguageDetector.resolveLanguagePair(
            text: sourceText,
            contextSentence: nil,
            pageSampleText: nil,
            preferredTargetIdentifier: "zh-Hans"
        )
        let hashKey = TranslationCoordinator.cacheKey(
            sourceText: sourceText,
            sourceLang: resolvedPair.source.minimalIdentifier,
            targetLang: resolvedPair.target.minimalIdentifier
        )
        cache.storage[hashKey] = CachedTranslationEntry(
            sourceText: sourceText,
            translatedText: "注意力机制无需循环即可建模全局依赖。",
            sourceLang: "en",
            targetLang: "zh-Hans"
        )

        coordinator.translateSelection(
            makeSelection(text: sourceText),
            targetLanguageIdentifier: "zh-Hans",
            cacheStore: cache
        )

        XCTAssertTrue(coordinator.isPresented)
        XCTAssertNil(coordinator.claimPendingJob())
        XCTAssertEqual(
            coordinator.phase,
            .translated(
                text: "注意力机制无需循环即可建模全局依赖。",
                detectedSourceLanguage: "en",
                fromCache: true
            )
        )
    }

    @MainActor
    func testCacheMissPersistsResultAndIgnoresStaleJobCompletionRace() throws {
        let cache = InMemoryTranslationCacheStore()
        let dictionary = StubDictionaryLookupService()
        dictionary.entries["Transformer"] = DictionaryEntry(term: "Transformer", definition: "A neural architecture")
        let coordinator = TranslationCoordinator()

        // Job 1 starts
        coordinator.translateSelection(
            makeSelection(text: "Transformer", isShortTerm: true),
            targetLanguageIdentifier: "zh-Hans",
            cacheStore: cache,
            dictionaryService: dictionary
        )
        let firstJob = try XCTUnwrap(coordinator.claimPendingJob())
        XCTAssertEqual(coordinator.phase, .loading)
        XCTAssertEqual(dictionary.lookedUpTerms, ["Transformer"])

        // Job 2 supersedes Job 1 before Job 1 completes
        coordinator.translateSelection(
            makeSelection(text: "Multi-Head Attention", isShortTerm: false),
            targetLanguageIdentifier: "zh-Hans",
            cacheStore: cache,
            dictionaryService: dictionary
        )
        let secondJob = try XCTUnwrap(coordinator.claimPendingJob())
        XCTAssertNotEqual(firstJob.jobID, secondJob.jobID)

        // Stale Job 1 finishes late -> persisted to cache, but MUST NOT overwrite Job 2's loading phase
        coordinator.completePrimary(firstJob, translatedText: "变换器", detectedSourceLanguage: "en")
        XCTAssertEqual(coordinator.phase, .loading)
        XCTAssertEqual(cache.storage[firstJob.hashKey]?.translatedText, "变换器")

        // Stale Job 1 failing also MUST NOT clobber Job 2
        coordinator.failJob(firstJob, error: TranslationError.internalError)
        XCTAssertEqual(coordinator.phase, .loading)

        // Active Job 2 finishes -> updates phase and caches result
        coordinator.completePrimary(secondJob, translatedText: "多头注意力", detectedSourceLanguage: "en")
        XCTAssertEqual(
            coordinator.phase,
            .translated(text: "多头注意力", detectedSourceLanguage: "en", fromCache: false)
        )
        XCTAssertEqual(cache.storage[secondJob.hashKey]?.translatedText, "多头注意力")
    }

    @MainActor
    func testErrorMappingCtrlHoverDeduplicationAndDismiss() throws {
        let cache = InMemoryTranslationCacheStore()
        let coordinator = TranslationCoordinator()

        let selection = makeSelection(
            text: "Attention",
            page: 4,
            anchor: CGRect(x: 100, y: 200, width: 60, height: 14),
            isShortTerm: true
        )
        coordinator.translateSelection(
            selection,
            targetLanguageIdentifier: "zh-Hans",
            cacheStore: cache,
            trigger: .ctrlMouse
        )
        let initialJob = try XCTUnwrap(coordinator.claimPendingJob())

        // Same word & nearby anchor via Ctrl+Hover must not churn jobID, and an already-claimed job must not re-run.
        let jitteredSelection = makeSelection(
            text: "Attention",
            page: 4,
            anchor: CGRect(x: 102, y: 202, width: 60, height: 14),
            isShortTerm: true
        )
        coordinator.translateSelection(
            jitteredSelection,
            targetLanguageIdentifier: "zh-Hans",
            cacheStore: cache,
            trigger: .ctrlMouse
        )
        XCTAssertEqual(coordinator.activeTranslationJobID, initialJob.jobID)
        XCTAssertNil(coordinator.claimPendingJob())

        // Error mapping produces friendly Chinese guidance
        coordinator.failJob(initialJob, error: TranslationError.unableToIdentifyLanguage)
        if case .failed(let msg) = coordinator.phase {
            XCTAssertTrue(msg.contains("无法自动识别语言"))
        } else {
            XCTFail("Expected failed phase")
        }

        coordinator.dismiss()
        XCTAssertFalse(coordinator.isPresented)
        XCTAssertEqual(coordinator.phase, .idle)
        XCTAssertNil(coordinator.claimPendingJob())
    }
}
