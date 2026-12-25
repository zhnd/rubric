import CoreGraphics
import Foundation

enum PDFSelectionAction: Sendable {
    case lookup
    case translate
    case askAgent
    case deepTranslate
    case explain
    case markup(PDFMarkupKind, PDFMarkupColor)
    case removeMarkup
    case addNote(PDFMarkupColor)
    case copy
}

enum BlankPDFContextAction: Sendable {
    case zoomIn
    case zoomOut
    case actualSize
    case zoomToFit
    case displayLayout(PDFDisplayLayout)
    case addStickyNote
    case toggleBookmark
}

struct PDFSelectionContext: Sendable, Equatable {
    let rawText: String
    let cleanedText: String
    let page: Int
    let pageRects: [[Double]]
    let viewAnchorRect: CGRect
    let isShortTerm: Bool
    let contextSentence: String?
    let pageSampleText: String?
    let hasOverlappingMarkup: Bool

    init(
        rawText: String,
        cleanedText: String,
        page: Int,
        pageRects: [[Double]],
        viewAnchorRect: CGRect,
        isShortTerm: Bool,
        contextSentence: String? = nil,
        pageSampleText: String? = nil,
        hasOverlappingMarkup: Bool = false
    ) {
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.page = page
        self.pageRects = pageRects
        self.viewAnchorRect = viewAnchorRect
        self.isShortTerm = isShortTerm
        self.contextSentence = contextSentence
        self.pageSampleText = pageSampleText
        self.hasOverlappingMarkup = hasOverlappingMarkup
    }
}

struct PDFSearchMatch: Identifiable, Sendable, Equatable {
    let id: UUID
    let page: Int
    let rects: [[Double]]
    let snippet: String

    init(id: UUID = UUID(), page: Int, rects: [[Double]], snippet: String) {
        self.id = id
        self.page = page
        self.rects = rects
        self.snippet = snippet
    }
}

enum AnnotationContextMenuAction: Sendable {
    case edit
    case changeColor(PDFMarkupColor)
    case changeKind(PDFMarkupKind)
    case sendToAgent
    case delete
}
