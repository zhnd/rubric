import AVFoundation
import CoreServices
import Foundation
import NaturalLanguage
import Observation
import OSLog

@MainActor
protocol DictionaryLookupServing: AnyObject {
    func lookup(text: String) -> DictionaryEntry?
}

private final class SpeechSynthesizerDelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onFinished: (@Sendable (ObjectIdentifier) -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinished?(ObjectIdentifier(utterance))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinished?(ObjectIdentifier(utterance))
    }
}

@Observable
@MainActor
final class DictionaryLookupService: DictionaryLookupServing {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "DictionaryLookupService")
    private let synthesizer = AVSpeechSynthesizer()
    private let speechDelegate = SpeechSynthesizerDelegateProxy()
    private let rawDefinitionProvider: @MainActor (String) -> String?
    private var activeUtteranceID: ObjectIdentifier?
    var isSpeaking: Bool = false

    init(
        rawDefinitionProvider: @escaping @MainActor (String) -> String? = DictionaryLookupService.systemDCSDefinition
    ) {
        self.rawDefinitionProvider = rawDefinitionProvider
        synthesizer.delegate = speechDelegate
        speechDelegate.onFinished = { [weak self] finishedID in
            Task { @MainActor [weak self] in
                guard let self, self.activeUtteranceID == finishedID else { return }
                self.activeUtteranceID = nil
                self.isSpeaking = false
            }
        }
    }

    func lookup(text: String) -> DictionaryEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. Direct lookup on exact selection
        if let direct = performDCSLookup(query: trimmed, queriedTerm: trimmed, isStemFallback: false) {
            return direct
        }

        // 2. Lowercase normalization (helps capitalized title-case words)
        let lowered = trimmed.lowercased()
        if lowered != trimmed,
           let lowerEntry = performDCSLookup(query: lowered, queriedTerm: trimmed, isStemFallback: false) {
            return lowerEntry
        }

        // 3. Stem / lemma fallback for single academic neologisms (e.g., "Agentic" -> "agent")
        if !trimmed.contains(where: { $0.isWhitespace }) {
            for candidate in stemCandidates(for: lowered) {
                if let stemEntry = performDCSLookup(query: candidate, queriedTerm: trimmed, isStemFallback: true) {
                    return stemEntry
                }
            }
        }

        Self.logger.debug("No dictionary definition found for term")
        return nil
    }

    private func performDCSLookup(
        query: String,
        queriedTerm: String,
        isStemFallback: Bool
    ) -> DictionaryEntry? {
        guard let rawDefinition = rawDefinitionProvider(query)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDefinition.isEmpty else {
            return nil
        }

        return DictionaryDefinitionParser.parse(
            rawDefinition: rawDefinition,
            fallbackTerm: query,
            queriedTerm: queriedTerm,
            isStemFallback: isStemFallback
        )
    }

    private static func systemDCSDefinition(for query: String) -> String? {
        let cfText = query as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(cfText))
        guard let unmanaged = DCSCopyTextDefinition(nil, cfText, range) else {
            return nil
        }
        return unmanaged.takeRetainedValue() as String
    }

    private func stemCandidates(for loweredWord: String) -> [String] {
        var candidates: [String] = []

        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = loweredWord
        let (lemmaTag, _) = tagger.tag(at: loweredWord.startIndex, unit: .word, scheme: .lemma)
        if let lemma = lemmaTag?.rawValue.lowercased(),
           lemma != loweredWord,
           lemma.count >= 3 {
            candidates.append(lemma)
        }

        let suffixRules: [(suffix: String, replacement: String)] = [
            ("ically", ""),
            ("ical", ""),
            ("ic", ""),
            ("ity", ""),
            ("ization", "ize"),
            ("isation", "ise"),
            ("ation", "ate"),
            ("ment", ""),
            ("ness", ""),
            ("able", ""),
            ("ible", ""),
            ("less", ""),
            ("ful", ""),
            ("ly", ""),
            ("ing", ""),
            ("ed", ""),
            ("es", ""),
            ("s", "")
        ]

        for rule in suffixRules {
            guard loweredWord.hasSuffix(rule.suffix) else { continue }
            let stem = String(loweredWord.dropLast(rule.suffix.count)) + rule.replacement
            if stem.count >= 3, stem != loweredWord, !candidates.contains(stem) {
                candidates.append(stem)
            }
        }

        return candidates
    }

    func speak(_ text: String, languageCode: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let resolvedLanguage = languageCode ?? Self.inferredSpeechLanguage(for: trimmed)
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: resolvedLanguage)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        activeUtteranceID = ObjectIdentifier(utterance)
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        activeUtteranceID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    private static func inferredSpeechLanguage(for text: String) -> String {
        let detected = TranslationLanguageDetector.detectSourceLanguageIdentifier(
            text: text,
            contextSentence: nil,
            pageSampleText: nil
        )
        switch detected {
        case "zh-Hans", "zh": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "de": return "de-DE"
        case "fr": return "fr-FR"
        case "es": return "es-ES"
        default: return "en-US"
        }
    }
}
