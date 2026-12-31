import CoreGraphics
import Foundation
import NaturalLanguage
import OSLog
import SwiftData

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

        if let scriptLang = detectNonLatinScriptLanguage(in: trimmed) {
            return scriptLang
        }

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
