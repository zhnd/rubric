import AVFoundation
import CoreServices
import Foundation
import NaturalLanguage
import Observation
import OSLog

struct DictionarySense: Sendable, Equatable, Identifiable {
    let id: Int
    let indexLabel: String?
    let meaning: String
    let examples: [String]
}

struct DictionarySection: Sendable, Equatable, Identifiable {
    let id: Int
    let partOfSpeech: String
    let badge: String
    let inflectionNote: String?
    let senses: [DictionarySense]
}

struct DictionaryEntry: Sendable, Equatable {
    let term: String
    let definition: String
    let headword: String
    let phonetics: [String]
    let sections: [DictionarySection]
    let isStemFallback: Bool
    let queriedTerm: String

    init(
        term: String,
        definition: String,
        headword: String? = nil,
        phonetics: [String] = [],
        sections: [DictionarySection] = [],
        isStemFallback: Bool = false,
        queriedTerm: String? = nil
    ) {
        self.term = term
        self.definition = definition
        self.headword = headword ?? term
        self.phonetics = phonetics
        self.sections = sections
        self.isStemFallback = isStemFallback
        self.queriedTerm = queriedTerm ?? term
    }
}

enum DictionaryDefinitionParser {
    private static let circledNumerals: [Character: String] = [
        "①": "1", "②": "2", "③": "3", "④": "4", "⑤": "5",
        "⑥": "6", "⑦": "7", "⑧": "8", "⑨": "9", "⑩": "10",
        "⑪": "11", "⑫": "12", "⑬": "13", "⑭": "14", "⑮": "15"
    ]

    private static let posCatalog: [(pattern: String, label: String, badge: String)] = [
        ("transitive verb", "transitive verb", "vt."),
        ("intransitive verb", "intransitive verb", "vi."),
        ("auxiliary verb", "auxiliary verb", "aux."),
        ("modal verb", "modal verb", "modal"),
        ("linking verb", "linking verb", "link v."),
        ("phrasal verbs", "phrasal verbs", "phr."),
        ("noun", "noun", "n."),
        ("adjective", "adjective", "adj."),
        ("adverb", "adverb", "adv."),
        ("verb", "verb", "v."),
        ("preposition", "preposition", "prep."),
        ("conjunction", "conjunction", "conj."),
        ("pronoun", "pronoun", "pron."),
        ("determiner", "determiner", "det."),
        ("exclamation", "exclamation", "excl."),
        ("interjection", "interjection", "interj."),
        ("abbreviation", "abbreviation", "abbr."),
        ("prefix", "prefix", "pref."),
        ("suffix", "suffix", "suff."),
        ("idiom", "idiom", "idiom")
    ]

    nonisolated static func parse(
        rawDefinition: String,
        fallbackTerm: String,
        queriedTerm: String,
        isStemFallback: Bool = false
    ) -> DictionaryEntry {
        let cleaned = rawDefinition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return DictionaryEntry(
                term: fallbackTerm,
                definition: "",
                headword: fallbackTerm,
                phonetics: [],
                sections: [],
                isStemFallback: isStemFallback,
                queriedTerm: queriedTerm
            )
        }

        let (headword, phonetics, body) = extractHeader(from: cleaned, fallbackTerm: fallbackTerm)
        let sections = parseSections(from: body)

        return DictionaryEntry(
            term: headword.isEmpty ? fallbackTerm : headword,
            definition: cleaned,
            headword: headword.isEmpty ? fallbackTerm : headword,
            phonetics: phonetics,
            sections: sections,
            isStemFallback: isStemFallback,
            queriedTerm: queriedTerm
        )
    }

    private nonisolated static func extractHeader(
        from raw: String,
        fallbackTerm: String
    ) -> (headword: String, phonetics: [String], body: String) {
        // macOS Oxford dictionaries use "headword | BrE ..., AmE ... | body"
        if let firstPipe = raw.firstIndex(of: "|") {
            let afterFirst = raw.index(after: firstPipe)
            if let secondPipe = raw[afterFirst...].firstIndex(of: "|") {
                let rawHead = String(raw[..<firstPipe]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawPhonetic = String(raw[afterFirst..<secondPipe]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = String(raw[raw.index(after: secondPipe)...]).trimmingCharacters(in: .whitespacesAndNewlines)

                let phonetics = splitPhonetics(rawPhonetic)
                let headword = rawHead.isEmpty ? fallbackTerm : rawHead
                return (headword, phonetics, rest)
            }
        }
        return (fallbackTerm, [], raw)
    }

    private nonisolated static func splitPhonetics(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        // Keep "BrE ..." and "AmE ..." grouped cleanly even if one has comma-separated variants
        if raw.contains("BrE ") || raw.contains("AmE ") {
            var results: [String] = []
            if let amRange = raw.range(of: "AmE ") {
                let beforeAm = String(raw[..<amRange.lowerBound])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
                let amPart = String(raw[amRange.lowerBound...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
                if !beforeAm.isEmpty {
                    results.append(formatPhoneticTag(beforeAm))
                }
                if !amPart.isEmpty {
                    results.append(formatPhoneticTag(amPart))
                }
                return results
            }
            return [formatPhoneticTag(raw)]
        }
        return ["/\(raw)/"]
    }

    private nonisolated static func formatPhoneticTag(_ segment: String) -> String {
        if segment.hasPrefix("BrE ") {
            let ipa = String(segment.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return "英 /\(ipa)/"
        }
        if segment.hasPrefix("AmE ") {
            let ipa = String(segment.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return "美 /\(ipa)/"
        }
        return "/\(segment)/"
    }

    private nonisolated static func parseSections(from body: String) -> [DictionarySection] {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Separate trailing PHRASAL VERBS / IDIOMS block if present
        var mainPart = trimmed
        var phrasalPart: String?
        if let phrasalRange = mainPart.range(of: "PHRASAL VERBS") {
            let tail = String(mainPart[phrasalRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            mainPart = String(mainPart[..<phrasalRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                phrasalPart = tail
            }
        }

        var rawBlocks: [String] = []
        // Split lettered POS sections like "A. noun ... B. transitive verb ..."
        let letterPattern = /(?:^|\s)([A-F])\.\s+(?=(?:transitive verb|intransitive verb|auxiliary verb|modal verb|linking verb|noun|adjective|adverb|verb|preposition|conjunction|pronoun|determiner|exclamation|interjection))/
        let matches = Array(mainPart.matches(of: letterPattern))
        if matches.count >= 2 {
            for idx in matches.indices {
                let start = matches[idx].range.lowerBound
                let end = (idx + 1 < matches.count) ? matches[idx + 1].range.lowerBound : mainPart.endIndex
                let slice = String(mainPart[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                // Strip leading "A. ", "B. "
                let stripped = slice.replacing(/^[A-F]\.\s+/, with: "")
                if !stripped.isEmpty {
                    rawBlocks.append(stripped)
                }
            }
        } else if !mainPart.isEmpty {
            let stripped = mainPart.replacing(/^[A-F]\.\s+/, with: "")
            rawBlocks.append(stripped)
        }

        var sections: [DictionarySection] = []
        var nextId = 0

        for block in rawBlocks {
            let (posLabel, posBadge, remainder) = extractLeadingPOS(from: block)
            let (inflection, sensesBody) = extractInflectionNote(from: remainder)
            let senses = parseSenses(from: sensesBody)
            if !senses.isEmpty {
                sections.append(
                    DictionarySection(
                        id: nextId,
                        partOfSpeech: posLabel,
                        badge: posBadge,
                        inflectionNote: inflection,
                        senses: senses
                    )
                )
                nextId += 1
            }
        }

        if let phrasalPart {
            let senses = [DictionarySense(id: 0, indexLabel: nil, meaning: phrasalPart, examples: [])]
            sections.append(
                DictionarySection(
                    id: nextId,
                    partOfSpeech: "phrasal verbs",
                    badge: "phr.",
                    inflectionNote: nil,
                    senses: senses
                )
            )
        }

        if sections.isEmpty {
            return [
                DictionarySection(
                    id: 0,
                    partOfSpeech: "definition",
                    badge: "释义",
                    inflectionNote: nil,
                    senses: [DictionarySense(id: 0, indexLabel: nil, meaning: trimmed, examples: [])]
                )
            ]
        }

        return sections
    }

    private nonisolated static func extractLeadingPOS(
        from block: String
    ) -> (label: String, badge: String, remainder: String) {
        let lower = block.lowercased()
        for entry in posCatalog {
            if lower.hasPrefix(entry.pattern) {
                let endIdx = block.index(block.startIndex, offsetBy: entry.pattern.count)
                if endIdx == block.endIndex || block[endIdx].isWhitespace || block[endIdx] == "," || block[endIdx] == ";" {
                    let rest = String(block[endIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (entry.label, entry.badge, rest)
                }
            }
        }
        return ("definition", "释义", block)
    }

    private nonisolated static func extractInflectionNote(
        from text: String
    ) -> (note: String?, body: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, "") }

        // If inflection cues appear before the first circled numeral ①, pull them into a clean metadata note.
        let inflectionPrefixes = ["present participle ", "past tense", "plural ", "comparative ", "superlative ", "uncountable", "countable"]
        let lower = trimmed.lowercased()
        guard inflectionPrefixes.contains(where: { lower.hasPrefix($0) }),
              let firstSenseIndex = trimmed.firstIndex(where: { circledNumerals[$0] != nil }) else {
            return (nil, trimmed)
        }

        let note = String(trimmed[..<firstSenseIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(trimmed[firstSenseIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (note.isEmpty ? nil : note, rest)
    }

    private nonisolated static func parseSenses(from text: String) -> [DictionarySense] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // 1. Primary path: Oxford Eng-Ch circled numerals ① ② ③ ...
        let circledIndices = trimmed.indices.filter { circledNumerals[trimmed[$0]] != nil }
        if !circledIndices.isEmpty {
            var senses: [DictionarySense] = []
            for idx in circledIndices.indices {
                let markerIdx = circledIndices[idx]
                let markerChar = trimmed[markerIdx]
                let contentStart = trimmed.index(after: markerIdx)
                let contentEnd = (idx + 1 < circledIndices.count) ? circledIndices[idx + 1] : trimmed.endIndex
                let rawChunk = String(trimmed[contentStart..<contentEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                let (meaning, examples) = splitExamples(from: rawChunk)
                if !meaning.isEmpty || !examples.isEmpty {
                    senses.append(
                        DictionarySense(
                            id: senses.count,
                            indexLabel: circledNumerals[markerChar],
                            meaning: meaning,
                            examples: examples
                        )
                    )
                }
            }
            return senses
        }

        // 2. Secondary path: English NOAD numbered senses "1 ... 2 ..." or bullet "•"
        let (meaning, examples) = splitExamples(from: trimmed)
        guard !meaning.isEmpty || !examples.isEmpty else { return [] }
        return [DictionarySense(id: 0, indexLabel: nil, meaning: meaning, examples: examples)]
    }

    private nonisolated static func splitExamples(from chunk: String) -> (meaning: String, examples: [String]) {
        // Split on Oxford example triangle "▸" or bullet "•"
        let separator: Character = chunk.contains("▸") ? "▸" : "•"
        guard chunk.contains(separator) else {
            return (chunk.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        let parts = chunk.split(separator: separator, omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first else {
            return (chunk.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        let examples = parts.dropFirst().filter { !$0.isEmpty }
        return (first, Array(examples.prefix(2)))
    }
}

@MainActor
protocol DictionaryLookupServing: AnyObject {
    func lookup(text: String) -> DictionaryEntry?
}

@Observable
@MainActor
final class DictionaryLookupService: DictionaryLookupServing {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "DictionaryLookupService")
    private let synthesizer = AVSpeechSynthesizer()
    var isSpeaking: Bool = false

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
        let cfText = query as CFString
        let fullRange = CFRange(location: 0, length: CFStringGetLength(cfText))
        let termRange = DCSGetTermRangeInString(nil, cfText, 0)

        let lookupRange: CFRange
        let resolvedTerm: String
        if termRange.location != kCFNotFound, termRange.length > 0 {
            lookupRange = termRange
            if let sub = CFStringCreateWithSubstring(nil, cfText, termRange) {
                resolvedTerm = sub as String
            } else {
                resolvedTerm = query
            }
        } else {
            lookupRange = fullRange
            resolvedTerm = query
        }

        guard let rawDefinition = DCSCopyTextDefinition(nil, cfText, lookupRange)?.takeRetainedValue() as String? else {
            return nil
        }

        let cleanedDef = rawDefinition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedDef.isEmpty else { return nil }

        return DictionaryDefinitionParser.parse(
            rawDefinition: cleanedDef,
            fallbackTerm: resolvedTerm,
            queriedTerm: queriedTerm,
            isStemFallback: isStemFallback
        )
    }

    private func stemCandidates(for loweredWord: String) -> [String] {
        guard loweredWord.count >= 5,
              loweredWord.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) else {
            return []
        }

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

    func speak(_ text: String, languageCode: String = "en-US") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: languageCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        isSpeaking = true
        synthesizer.speak(utterance)

        Task { @MainActor [weak self] in
            while self?.synthesizer.isSpeaking == true {
                do {
                    try await Task.sleep(for: .milliseconds(150))
                } catch {
                    break
                }
            }
            self?.isSpeaking = false
        }
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }
}
