import CoreGraphics
import XCTest
@testable import Rubric

final class AcademicTextCleanerTests: XCTestCase {
    func testTwoColumnSeparationReadsLeftColumnBeforeRightColumn() {
        // Interleaved input order (top-to-bottom across both columns) to ensure geometry separates columns.
        let lines: [AcademicTextLine] = [
            AcademicTextLine(text: "Title Spanning Full Width", bounds: CGRect(x: 50, y: 740, width: 490, height: 18)),
            AcademicTextLine(text: "Left column line one", bounds: CGRect(x: 50, y: 690, width: 210, height: 12)),
            AcademicTextLine(text: "Right column line one", bounds: CGRect(x: 330, y: 690, width: 210, height: 12)),
            AcademicTextLine(text: "Left column line two", bounds: CGRect(x: 50, y: 674, width: 210, height: 12)),
            AcademicTextLine(text: "Right column line two", bounds: CGRect(x: 330, y: 674, width: 210, height: 12)),
            AcademicTextLine(text: "Left column line three.", bounds: CGRect(x: 50, y: 658, width: 160, height: 12)),
            AcademicTextLine(text: "Right column line three.", bounds: CGRect(x: 330, y: 658, width: 160, height: 12)),
            AcademicTextLine(text: "Footer note across page.", bounds: CGRect(x: 50, y: 80, width: 490, height: 10))
        ]

        let cleaned = AcademicTextCleaner.clean(lines: lines)

        let leftIndex = tryRangeStart(of: "Left column line one Left column line two Left column line three.", in: cleaned)
        let rightIndex = tryRangeStart(of: "Right column line one Right column line two Right column line three.", in: cleaned)
        let titleIndex = tryRangeStart(of: "Title Spanning Full Width", in: cleaned)
        let footerIndex = tryRangeStart(of: "Footer note across page.", in: cleaned)

        XCTAssertNotNil(titleIndex)
        XCTAssertNotNil(leftIndex)
        XCTAssertNotNil(rightIndex)
        XCTAssertNotNil(footerIndex)

        if let titleIndex, let leftIndex, let rightIndex, let footerIndex {
            XCTAssertLessThan(titleIndex, leftIndex)
            XCTAssertLessThan(leftIndex, rightIndex)
            XCTAssertLessThan(rightIndex, footerIndex)
        }
    }

    func testLineEndHyphenationRepair() {
        let raw = "We evaluate trans-\nformer models on multi-\nmodal benchmarks with soft\u{00AD}\nware tooling."
        let cleaned = AcademicTextCleaner.clean(rawText: raw)
        XCTAssertEqual(
            cleaned,
            "We evaluate transformer models on multimodal benchmarks with software tooling."
        )

        // Double hyphen and uppercase-following hyphen should not be stripped as a word-split hyphen.
        let withDoubleHyphen = AcademicTextCleaner.clean(rawText: "First part--\nsecond part and pre-\nTrained")
        XCTAssertEqual(withDoubleHyphen, "First part-- second part and pre- Trained")

        // Line-based hyphenation repair across column lines.
        let lines = [
            AcademicTextLine(text: "Attention replaces recur-", bounds: CGRect(x: 50, y: 600, width: 200, height: 12)),
            AcademicTextLine(text: "rence with self-attention.", bounds: CGRect(x: 50, y: 585, width: 200, height: 12))
        ]
        XCTAssertEqual(
            AcademicTextCleaner.clean(lines: lines),
            "Attention replaces recurrence with self-attention."
        )
    }

    func testHardWrapJoiningWithinParagraph() {
        let raw = "This sentence wraps\r\nacross multiple lines\rinside a single paragraph."
        XCTAssertEqual(
            AcademicTextCleaner.clean(rawText: raw),
            "This sentence wraps across multiple lines inside a single paragraph."
        )

        let cjkRaw = "深度学习模型在\n自然语言处理中表现优异。"
        XCTAssertEqual(
            AcademicTextCleaner.clean(rawText: cjkRaw),
            "深度学习模型在自然语言处理中表现优异。"
        )
    }

    func testGenuineParagraphBreakPreservation() {
        let raw = "First paragraph ends here.\n\nSecond paragraph starts here."
        XCTAssertEqual(
            AcademicTextCleaner.clean(rawText: raw),
            "First paragraph ends here.\n\nSecond paragraph starts here."
        )

        // Vertical gap (> 1.45 * medianLineStep) in lines preserves paragraph break.
        let lines = [
            AcademicTextLine(text: "First paragraph line one", bounds: CGRect(x: 50, y: 700, width: 220, height: 12)),
            AcademicTextLine(text: "ends right here.", bounds: CGRect(x: 50, y: 685, width: 120, height: 12)),
            AcademicTextLine(text: "Second paragraph begins", bounds: CGRect(x: 50, y: 655, width: 220, height: 12)),
            AcademicTextLine(text: "with normal spacing.", bounds: CGRect(x: 50, y: 640, width: 180, height: 12))
        ]
        XCTAssertEqual(
            AcademicTextCleaner.clean(lines: lines),
            "First paragraph line one ends right here.\n\nSecond paragraph begins with normal spacing."
        )
    }

    func testBulletedAndNumberedListPreservation() {
        let raw = """
        Key contributions:
        • First bullet point
        - Second bullet point
        * Third bullet point
        1. Numbered step one
        2) Numbered step two
        (3) Parenthesized step
        [4] Bracketed item
        """
        let cleaned = AcademicTextCleaner.clean(rawText: raw)
        let expected = [
            "Key contributions:",
            "• First bullet point",
            "- Second bullet point",
            "* Third bullet point",
            "1. Numbered step one",
            "2) Numbered step two",
            "(3) Parenthesized step",
            "[4] Bracketed item"
        ].joined(separator: "\n")
        XCTAssertEqual(cleaned, expected)

        let lineList = [
            AcademicTextLine(text: "Summary:", bounds: CGRect(x: 50, y: 700, width: 200, height: 12)),
            AcademicTextLine(text: "• Alpha item", bounds: CGRect(x: 50, y: 685, width: 180, height: 12)),
            AcademicTextLine(text: "1. Beta item", bounds: CGRect(x: 50, y: 670, width: 180, height: 12))
        ]
        XCTAssertEqual(
            AcademicTextCleaner.clean(lines: lineList),
            "Summary:\n• Alpha item\n1. Beta item"
        )
    }

    private func tryRangeStart(of needle: String, in haystack: String) -> String.Index? {
        haystack.range(of: needle)?.lowerBound
    }
}
