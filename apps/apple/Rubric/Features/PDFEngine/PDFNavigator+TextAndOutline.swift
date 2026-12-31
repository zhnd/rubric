import CoreGraphics
import Foundation
import PDFKit

extension PDFNavigator {
    // MARK: - Outline & Page Text Extraction

    func getOutline() -> [OutlineItem] {
        guard let doc = pdfView?.document ?? document,
              let root = doc.outlineRoot else {
            return []
        }
        return collectOutlineChildren(of: root, in: doc, depth: 0)
    }

    func getPageText(pages: [Int]) -> [String: String] {
        guard let doc = pdfView?.document ?? document else {
            return [:]
        }
        var seen = Set<Int>()
        var result: [String: String] = [:]
        for page in pages {
            guard seen.insert(page).inserted,
                  let zeroIndex = CoordinateMapper.toZeroBasedPageIndex(page, pageCount: doc.pageCount),
                  let pdfPage = doc.page(at: zeroIndex) else {
                continue
            }
            let rawText = pdfPage.string ?? ""
            result["\(page)"] = AcademicTextCleaner.clean(rawText: rawText)
        }
        return result
    }

    func makeDocumentContextSnapshot(
        documentId: String,
        title: String,
        filePath: String?
    ) -> ActivePDFDocumentContext? {
        guard let doc = pdfView?.document ?? document, doc.pageCount > 0 else {
            return nil
        }

        let totalPages = doc.pageCount
        let activePage = CoordinateMapper.clampOneBasedPage(currentPage, pageCount: totalPages)
        let outlineSummary = formatOutlineSummary(getOutline(), limit: 40)

        return ActivePDFDocumentContext(
            documentId: documentId,
            title: title,
            filePath: filePath,
            pageCount: totalPages,
            currentPage: activePage,
            outlineSummary: outlineSummary
        )
    }

    // MARK: - Full-Text Search

    func search(_ query: String, caseSensitive: Bool = false) {
        searchQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let doc = pdfView?.document ?? document else {
            searchMatches = []
            pdfView?.highlightedSelections = nil
            return
        }

        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let selections = doc.findString(trimmed, withOptions: options)
        pdfView?.highlightedSelections = selections
        searchMatches = selections.compactMap { selection in
            guard let firstPage = selection.pages.first else { return nil }
            let zeroIndex = doc.index(for: firstPage)
            guard zeroIndex != NSNotFound,
                  let oneBasedPage = CoordinateMapper.toOneBasedPage(zeroIndex, pageCount: doc.pageCount) else {
                return nil
            }
            let lineRects = selection.selectionsByLine().map {
                CoordinateMapper.toTuple($0.bounds(for: firstPage))
            }
            let matchBounds = selection.bounds(for: firstPage)
            let lineContext = firstPage.selectionForLine(at: CGPoint(x: matchBounds.midX, y: matchBounds.midY))?.string
            let rawSnippet = (lineContext?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? (lineContext ?? trimmed)
                : (selection.string ?? trimmed)
            let snippet = rawSnippet
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return PDFSearchMatch(page: oneBasedPage, rects: lineRects, snippet: snippet)
        }
    }

    func clearSearch() {
        searchQuery = ""
        searchMatches = []
        pdfView?.highlightedSelections = nil
    }

    // MARK: - Selection Context Extraction

    func buildSelectionContext(from selection: PDFSelection, in pdfView: RubricNSView) -> PDFSelectionContext? {
        guard let doc = pdfView.document,
              let primaryPage = selection.pages.first else {
            return nil
        }

        let rawText = selection.string ?? ""
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            return nil
        }

        let zeroIndex = doc.index(for: primaryPage)
        guard zeroIndex != NSNotFound,
              let oneBasedPage = CoordinateMapper.toOneBasedPage(zeroIndex, pageCount: doc.pageCount) else {
            return nil
        }

        let slices = PDFAnnotationEngine.splitSelectionByPage(selection, in: doc)
        let primarySlice = slices.first(where: { $0.pageIndex == zeroIndex })
        let lineRects = primarySlice?.lineRects ?? [selection.bounds(for: primaryPage)]
        let pageRects = CoordinateMapper.toTuples(lineRects)

        let cleaned: String
        if slices.count > 1 {
            cleaned = slices.map(\.cleanedText).filter { !$0.isEmpty }.joined(separator: "\n\n")
        } else {
            cleaned = primarySlice?.cleanedText ?? AcademicTextCleaner.clean(rawText: trimmedRaw)
        }

        let pageUnionBounds = selection.bounds(for: primaryPage)
        let viewAnchorRect = CoordinateMapper.convertToView(pageUnionBounds, on: primaryPage, in: pdfView)

        let wordCount = cleaned.split(whereSeparator: { $0.isWhitespace }).count
        let isShortTerm = !cleaned.contains("\n") && wordCount <= 3 && cleaned.count <= 64
        let contextSentence: String? = isShortTerm
            ? extractContextSentence(around: pageUnionBounds, term: cleaned, on: primaryPage)
            : nil
        let pageSampleText: String? = primaryPage.string.map { String($0.prefix(600)) }
        let hasOverlappingMarkup = annotationController.hasTextMarkupOverlapping(selection)

        return PDFSelectionContext(
            rawText: trimmedRaw,
            cleanedText: cleaned,
            page: oneBasedPage,
            pageRects: pageRects,
            viewAnchorRect: viewAnchorRect,
            isShortTerm: isShortTerm,
            contextSentence: contextSentence,
            pageSampleText: pageSampleText,
            hasOverlappingMarkup: hasOverlappingMarkup
        )
    }

    func refreshSelectionContext(from pdfView: RubricNSView) {
        if markupTool.continuousEnabled {
            if selectionContext != nil {
                selectionContext = nil
            }
            return
        }
        guard let selection = pdfView.currentSelection else {
            if selectionContext != nil {
                selectionContext = nil
            }
            return
        }
        selectionContext = buildSelectionContext(from: selection, in: pdfView)
    }

    // MARK: - Private Helpers

    private func formatOutlineSummary(_ items: [OutlineItem], depth: Int = 0, limit: Int = 40) -> String {
        var lines: [String] = []
        func walk(_ nodes: [OutlineItem], level: Int) {
            for node in nodes {
                guard lines.count < limit else { return }
                let indent = String(repeating: "  ", count: level)
                lines.append("\(indent)- \(node.title) [p.\(node.page)]")
                if !node.children.isEmpty {
                    walk(node.children, level: level + 1)
                }
            }
        }
        walk(items, level: depth)
        return lines.joined(separator: "\n")
    }

    private func collectOutlineChildren(
        of parent: PDFOutline,
        in document: PDFDocument,
        depth: Int
    ) -> [OutlineItem] {
        guard depth < Self.maxOutlineDepth else { return [] }
        var items: [OutlineItem] = []
        for idx in 0..<parent.numberOfChildren {
            guard let child = parent.child(at: idx) else { continue }
            let nested = collectOutlineChildren(of: child, in: document, depth: depth + 1)
            let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination

            let resolvedOneBasedPage: Int?
            if let destPage = destination?.page {
                let pageIndex = document.index(for: destPage)
                resolvedOneBasedPage = pageIndex != NSNotFound
                    ? CoordinateMapper.toOneBasedPage(pageIndex, pageCount: document.pageCount)
                    : nil
            } else {
                resolvedOneBasedPage = nil
            }

            let label = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let oneBasedPage = resolvedOneBasedPage {
                let title = label.isEmpty ? "Page \(oneBasedPage)" : label
                items.append(OutlineItem(title: title, page: oneBasedPage, children: nested))
            } else if !nested.isEmpty {
                if label.isEmpty {
                    items.append(contentsOf: nested)
                } else {
                    items.append(OutlineItem(title: label, page: nested[0].page, children: nested))
                }
            }
        }
        return items
    }

    private func extractContextSentence(
        around wordBounds: CGRect,
        term: String,
        on page: PDFPage
    ) -> String? {
        let center = CGPoint(x: wordBounds.midX, y: wordBounds.midY)
        guard let currentLine = page.selectionForLine(at: center),
              let currentLineText = currentLine.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !currentLineText.isEmpty else {
            return nil
        }

        let currentLineBounds = currentLine.bounds(for: page)
        let stepY = max(currentLineBounds.height * 1.35, 14)

        var collectedLines: [AcademicTextLine] = [
            AcademicTextLine(text: currentLineText, bounds: currentLineBounds)
        ]

        for dy in [stepY, -stepY] {
            let probePoint = CGPoint(x: wordBounds.midX, y: currentLineBounds.midY + dy)
            guard let neighbor = page.selectionForLine(at: probePoint),
                  let text = neighbor.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                continue
            }
            let neighborBounds = neighbor.bounds(for: page)
            let verticalDistance = abs(neighborBounds.midY - currentLineBounds.midY)
            let horizontalOverlap = min(neighborBounds.maxX, currentLineBounds.maxX) - max(neighborBounds.minX, currentLineBounds.minX)
            let heightRatio = max(neighborBounds.height, 1) / max(currentLineBounds.height, 1)
            if verticalDistance > 2,
               verticalDistance < max(currentLineBounds.height * 2.4, 34),
               horizontalOverlap > 0,
               heightRatio > 0.65 && heightRatio < 1.55 {
                let duplicate = collectedLines.contains { abs($0.bounds.midY - neighborBounds.midY) < 2 }
                if !duplicate {
                    collectedLines.append(AcademicTextLine(text: text, bounds: neighborBounds))
                }
            }
        }

        let merged = AcademicTextCleaner.clean(lines: collectedLines)
        guard !merged.isEmpty else { return nil }

        let segments = merged
            .components(separatedBy: CharacterSet(charactersIn: "\n"))
            .flatMap { line -> [String] in
                line.replacingOccurrences(of: ". ", with: ".\u{001F}")
                    .replacingOccurrences(of: "? ", with: "?\u{001F}")
                    .replacingOccurrences(of: "! ", with: "!\u{001F}")
                    .components(separatedBy: "\u{001F}")
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let matching = segments.first(where: { $0.range(of: term, options: .caseInsensitive) != nil }),
           matching.count > term.count + 4 {
            return String(matching.prefix(280))
        }
        if merged.count > term.count + 4 {
            return String(merged.prefix(280))
        }
        return nil
    }
}
