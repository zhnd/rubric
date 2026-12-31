import XCTest
@testable import Rubric

final class DictionaryDefinitionParserTests: XCTestCase {
    func testParsesOxfordEnglishChineseSingleSection() {
        let raw = "reproduction | BrE ˌriːprəˈdʌkʃn, AmE ˌriprəˈdəkʃən | noun ① uncountable Biology 繁殖 fánzhí ② countable (painting, artefact) 复制品 fùzhìpǐn ③ uncountable (process) 复制 fùzhì"
        let entry = DictionaryDefinitionParser.parse(
            rawDefinition: raw,
            fallbackTerm: "reproduction",
            queriedTerm: "reproduction"
        )

        XCTAssertEqual(entry.headword, "reproduction")
        XCTAssertEqual(entry.phonetics, ["英 /ˌriːprəˈdʌkʃn/", "美 /ˌriprəˈdəkʃən/"])
        XCTAssertEqual(entry.sections.count, 1)
        XCTAssertEqual(entry.sections[0].badge, "n.")
        XCTAssertEqual(entry.sections[0].senses.count, 3)
        XCTAssertEqual(entry.sections[0].senses[0].indexLabel, "1")
        XCTAssertTrue(entry.sections[0].senses[0].meaning.contains("繁殖"))
    }

    func testParsesMultiSectionWithInflectionExamplesAndPhrasalVerbs() {
        let raw = "bug | BrE bʌɡ, AmE bəɡ | A. noun ① informal (any insect) 虫子 chóngzi ② Computing 程序错误 chéngxù cuòwù▸ fix a bug 修复程序错误 B. transitive verb present participle bugging past tense, past participle bugged ① informal (annoy) 烦扰 fánrǎo PHRASAL VERBS bug off 滚开"
        let entry = DictionaryDefinitionParser.parse(
            rawDefinition: raw,
            fallbackTerm: "bug",
            queriedTerm: "bug"
        )

        XCTAssertEqual(entry.headword, "bug")
        XCTAssertEqual(entry.phonetics, ["英 /bʌɡ/", "美 /bəɡ/"])
        XCTAssertEqual(entry.sections.count, 3)
        XCTAssertEqual(entry.sections[0].badge, "n.")
        XCTAssertEqual(entry.sections[0].senses.count, 2)
        XCTAssertEqual(entry.sections[0].senses[1].examples, ["fix a bug 修复程序错误"])
        XCTAssertEqual(entry.sections[1].badge, "vt.")
        XCTAssertEqual(entry.sections[1].inflectionNote, "present participle bugging past tense, past participle bugged")
        XCTAssertEqual(entry.sections[2].badge, "phr.")
    }

    @MainActor
    func testDictionaryServiceStemFallbackForAgentic() throws {
        var queriedTerms: [String] = []
        let service = DictionaryLookupService(rawDefinitionProvider: { query in
            queriedTerms.append(query)
            if query == "agent" {
                return "agent | BrE ˈeɪdʒənt | noun ① 代理；智能体"
            }
            return nil
        })

        let entry = try XCTUnwrap(service.lookup(text: "Agentic"))
        XCTAssertEqual(entry.queriedTerm, "Agentic")
        XCTAssertEqual(entry.headword, "agent")
        XCTAssertTrue(entry.isStemFallback)
        XCTAssertFalse(entry.sections.isEmpty)
        XCTAssertTrue(queriedTerms.contains("Agentic"))
        XCTAssertTrue(queriedTerms.contains("agent"))
    }

    func testLanguageDetectorNeverReturnsAmbiguousNilAndUsesContext() {
        let agenticPair = TranslationLanguageDetector.resolveLanguagePair(
            text: "Agentic",
            contextSentence: "Agentic Bug Reproduction for Automated Program Repair at Scale",
            pageSampleText: nil,
            preferredTargetIdentifier: "zh-Hans"
        )
        XCTAssertEqual(agenticPair.source.minimalIdentifier, "en")
        XCTAssertTrue(agenticPair.target.minimalIdentifier.hasPrefix("zh"))

        // Even without context, single English words like "Agentic" or "reproduction" should resolve to English, not Romanian/French
        let isolatedPair = TranslationLanguageDetector.resolveLanguagePair(
            text: "Agentic",
            contextSentence: nil,
            pageSampleText: nil,
            preferredTargetIdentifier: "zh-Hans"
        )
        XCTAssertEqual(isolatedPair.source.minimalIdentifier, "en")

        // Chinese input with zh-Hans target auto-flips target to English so source != target
        let chinesePair = TranslationLanguageDetector.resolveLanguagePair(
            text: "大规模自动程序修复",
            contextSentence: nil,
            pageSampleText: nil,
            preferredTargetIdentifier: "zh-Hans"
        )
        XCTAssertTrue(chinesePair.source.minimalIdentifier.hasPrefix("zh"))
        XCTAssertEqual(chinesePair.target.minimalIdentifier, "en")
    }
}
