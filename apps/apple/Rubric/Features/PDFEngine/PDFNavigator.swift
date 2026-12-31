import AppKit
import Observation
import OSLog
import PDFKit

@Observable
@MainActor
final class PDFNavigator {
    static let logger = Logger(subsystem: "dev.rubric.app", category: "PDFNavigator")
    static let maxOutlineDepth = 16

    weak var pdfView: RubricNSView?
    let annotationController: PDFAnnotationController

    var document: PDFDocument? {
        didSet {
            pageCount = document?.pageCount ?? 0
            outlineItems = getOutline()
        }
    }

    var currentPage: Int = 1
    var pageCount: Int = 0
    var scaleFactor: Double = 1.0
    var outlineItems: [OutlineItem] = []
    var selectionContext: PDFSelectionContext?
    var searchQuery: String = ""
    var searchMatches: [PDFSearchMatch] = []

    var historyStack = ReadingHistoryStack()
    var displayLayout: PDFDisplayLayout = .singlePageContinuous
    var displaysAsBook: Bool = false
    var paperTheme: PDFPaperTheme = .original
    var markupTool: PDFMarkupToolState = PDFMarkupToolState()

    var onPageOrScaleChanged: ((Int, Double) -> Void)?
    var onSelectionAction: ((PDFSelectionAction, PDFSelectionContext) -> Void)?

    private var flashClearTask: Task<Void, Never>?

    init(annotationController: PDFAnnotationController? = nil) {
        self.annotationController = annotationController ?? PDFAnnotationController()
        self.annotationController.onAnnotationsMutated = { [weak self] in
            self?.invalidatePDFDisplay()
        }
    }

    var canGoBack: Bool { historyStack.canGoBack }
    var canGoForward: Bool { historyStack.canGoForward }

    var hasActiveTextSelection: Bool {
        guard let selection = pdfView?.currentSelection,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    func invalidatePDFDisplay() {
        guard let pdfView else { return }
        pdfView.needsDisplay = true
        pdfView.setNeedsDisplay(pdfView.bounds)
        if let docView = pdfView.documentView {
            docView.needsDisplay = true
            docView.setNeedsDisplay(docView.bounds)
        }
    }

    func attach(pdfView: RubricNSView) {
        self.pdfView = pdfView
        pdfView.customUndoManager = annotationController.undoManager
        if let doc = document, pdfView.document !== doc {
            pdfView.document = doc
        }
        pdfView.applyDisplayLayout(displayLayout, displaysAsBook: displaysAsBook)
        pdfView.applyPaperTheme(paperTheme)
        pdfView.continuousMarkupTool = markupTool
    }

    func load(
        document: PDFDocument,
        initialPageIndex: Int,
        initialScaleFactor: Double
    ) {
        self.document = document
        self.pageCount = document.pageCount
        self.outlineItems = getOutline()
        self.selectionContext = nil
        self.searchMatches = []
        self.historyStack.reset()

        if let pdfView {
            pdfView.document = document
            pdfView.applyDisplayLayout(displayLayout, displaysAsBook: displaysAsBook)
            pdfView.applyPaperTheme(paperTheme)
            if initialScaleFactor > 0.1 {
                pdfView.autoScales = false
                pdfView.scaleFactor = CGFloat(initialScaleFactor)
            } else {
                pdfView.autoScales = true
            }
            let clampedIndex = min(max(initialPageIndex, 0), max(document.pageCount - 1, 0))
            if let page = document.page(at: clampedIndex) {
                pdfView.go(to: page)
            }
            scaleFactor = Double(pdfView.scaleFactor)
        }

        currentPage = CoordinateMapper.clampOneBasedPage(initialPageIndex + 1, pageCount: document.pageCount)
    }

    // MARK: - Navigation & History

    @discardableResult
    func jumpTo(
        page: Int,
        rects: [[Double]]? = nil,
        flash: Bool = true,
        recordHistory: Bool = false
    ) -> Bool {
        guard let doc = pdfView?.document ?? document,
              let zeroIndex = CoordinateMapper.toZeroBasedPageIndex(page, pageCount: doc.pageCount),
              let pdfPage = doc.page(at: zeroIndex) else {
            Self.logger.warning("jumpTo rejected out-of-range page=\(page)")
            return false
        }

        if recordHistory {
            historyStack.recordJump(
                from: ReadingLocation(page: currentPage),
                to: ReadingLocation(page: page, rects: rects)
            )
        }

        clearCtrlHoverHighlight()
        currentPage = page
        if let pdfView {
            pdfView.go(to: pdfPage)
            if let rects, !rects.isEmpty, let targetRect = CoordinateMapper.unionRect(fromTuples: rects) {
                let paddedRect = targetRect.insetBy(dx: -24, dy: -24)
                pdfView.go(to: paddedRect, on: pdfPage)
            }
            if flash {
                flashPageIndicator(on: pdfPage, rects: rects)
            }
        }
        return true
    }

    @discardableResult
    func goBack() -> Bool {
        let current = ReadingLocation(page: currentPage)
        guard let target = historyStack.goBack(current: current) else { return false }
        return jumpTo(page: target.page, rects: target.rects, flash: false, recordHistory: false)
    }

    @discardableResult
    func goForward() -> Bool {
        let current = ReadingLocation(page: currentPage)
        guard let target = historyStack.goForward(current: current) else { return false }
        return jumpTo(page: target.page, rects: target.rects, flash: false, recordHistory: false)
    }

    // MARK: - Layout, Zoom & Paper Theme

    func setDisplayLayout(_ layout: PDFDisplayLayout, displaysAsBook: Bool? = nil) {
        displayLayout = layout
        if let displaysAsBook {
            self.displaysAsBook = displaysAsBook
        }
        pdfView?.applyDisplayLayout(displayLayout, displaysAsBook: self.displaysAsBook)
    }

    func setDisplaysAsBook(_ enabled: Bool) {
        displaysAsBook = enabled
        pdfView?.applyDisplayLayout(displayLayout, displaysAsBook: displaysAsBook)
    }

    func setPaperTheme(_ theme: PDFPaperTheme) {
        paperTheme = theme
        pdfView?.applyPaperTheme(theme)
    }

    func zoomIn() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.zoomIn(nil)
        scaleFactor = Double(pdfView.scaleFactor)
    }

    func zoomOut() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.zoomOut(nil)
        scaleFactor = Double(pdfView.scaleFactor)
    }

    func setActualSize() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        scaleFactor = 1.0
    }

    func zoomToFit() {
        guard let pdfView else { return }
        pdfView.autoScales = true
        scaleFactor = Double(pdfView.scaleFactor)
    }

    // MARK: - Markup Tool & Selection Commands

    func toggleContinuousMarkup() {
        markupTool.continuousEnabled.toggle()
        pdfView?.continuousMarkupTool = markupTool
        if markupTool.continuousEnabled {
            selectionContext = nil
        }
    }

    func selectMarkupTool(kind: PDFMarkupKind, color: PDFMarkupColor, enableContinuous: Bool? = nil) {
        markupTool.kind = kind
        markupTool.color = color
        if let enableContinuous {
            markupTool.continuousEnabled = enableContinuous
        }
        pdfView?.continuousMarkupTool = markupTool
        if markupTool.continuousEnabled {
            selectionContext = nil
        }
    }

    func clearSelection() {
        pdfView?.currentSelection = nil
        selectionContext = nil
    }

    func removeMarkupInCurrentSelection() {
        guard let pdfView,
              let selection = pdfView.currentSelection,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return
        }
        _ = annotationController.removeTextMarkup(in: selection)
        clearSelection()
    }

    func anchorViewRect(for item: PDFAnnotationItem) -> CGRect {
        guard let pdfView,
              let doc = pdfView.document ?? document,
              let page = doc.page(at: item.pageIndex) else {
            return CGRect(x: 200, y: 300, width: 120, height: 24)
        }
        return CoordinateMapper.convertToView(item.bounds, on: page, in: pdfView)
    }

    func presentEditPopover(for item: PDFAnnotationItem) {
        _ = jumpTo(page: item.page, rects: item.pageRects, flash: false, recordHistory: true)
        pdfView?.layoutSubtreeIfNeeded()
        guard let annotation = annotationController.annotation(for: item.id) else { return }
        let anchor = anchorViewRect(for: item)
        annotationController.presentEdit(for: annotation, anchorRect: anchor)
    }

    @discardableResult
    func applyMarkupToCurrentSelection(
        kind: PDFMarkupKind,
        color: PDFMarkupColor,
        openEditAfter: Bool = false,
        allowToggleRemoval: Bool = true
    ) -> [PDFAnnotationItem] {
        guard let pdfView,
              let selection = pdfView.currentSelection,
              let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return []
        }

        let created = annotationController.addMarkup(
            for: selection,
            kind: kind,
            color: color,
            allowToggleRemoval: openEditAfter ? false : allowToggleRemoval
        )
        clearSelection()
        if openEditAfter, let first = created.first,
           let annotation = annotationController.annotation(for: first.id) {
            annotationController.presentEdit(for: annotation, anchorRect: anchorViewRect(for: first))
        }
        return created
    }

    @discardableResult
    func applyMarkup(
        onPage oneBasedPage: Int,
        pageRects: [[Double]],
        kind: PDFMarkupKind,
        color: PDFMarkupColor,
        allowToggleRemoval: Bool = true
    ) -> [PDFAnnotationItem] {
        clearCtrlHoverHighlight()
        let created = annotationController.addMarkup(
            onPage: oneBasedPage,
            pageRects: pageRects,
            kind: kind,
            color: color,
            allowToggleRemoval: allowToggleRemoval
        )
        clearSelection()
        return created
    }

    func teardown() {
        flashClearTask?.cancel()
        flashClearTask = nil
        clearFlashAnnotations()
        clearCtrlHoverHighlight()
        onPageOrScaleChanged = nil
        onSelectionAction = nil
        annotationController.teardown()
    }

    func updateViewportState(from pdfView: RubricNSView) {
        guard let doc = pdfView.document else { return }
        pageCount = doc.pageCount
        if let page = pdfView.currentPage {
            let idx = doc.index(for: page)
            if idx != NSNotFound,
               let oneBased = CoordinateMapper.toOneBasedPage(idx, pageCount: doc.pageCount) {
                currentPage = oneBased
            }
        }
        scaleFactor = Double(pdfView.scaleFactor)
        let zeroIndex = max(currentPage - 1, 0)
        onPageOrScaleChanged?(zeroIndex, scaleFactor)

        if let activeEdit = annotationController.activeEdit,
           let item = annotationController.item(for: activeEdit.id) {
            annotationController.updateActiveEditAnchor(anchorViewRect(for: item))
        }
    }

    // MARK: - Transient Visual Overlays (Flash & Ctrl-Hover)

    func showCtrlHoverHighlight(page oneBasedPage: Int, rects: [[Double]]) {
        clearCtrlHoverHighlight()
        guard let doc = pdfView?.document ?? document,
              let zeroIndex = CoordinateMapper.toZeroBasedPageIndex(oneBasedPage, pageCount: doc.pageCount),
              let page = doc.page(at: zeroIndex) else {
            return
        }
        for rect in CoordinateMapper.fromTuples(rects) {
            let annotation = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            annotation.color = NSColor.controlAccentColor.withAlphaComponent(0.22)
            annotation.userName = PDFAnnotationEngine.ctrlHoverHighlightOwner
            page.addAnnotation(annotation)
        }
    }

    func clearCtrlHoverHighlight() {
        guard let doc = pdfView?.document ?? document else { return }
        for pageIndex in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIndex) else { continue }
            let hoverHighlights = page.annotations.filter { $0.userName == PDFAnnotationEngine.ctrlHoverHighlightOwner }
            for annotation in hoverHighlights {
                page.removeAnnotation(annotation)
            }
        }
    }

    private func flashPageIndicator(on page: PDFPage, rects: [[Double]]?) {
        flashClearTask?.cancel()
        clearFlashAnnotations()

        let targetRects: [CGRect]
        if let rects, !rects.isEmpty {
            let parsed = CoordinateMapper.fromTuples(rects)
            targetRects = parsed.isEmpty ? [defaultCitationFlashRect(for: page)] : parsed
        } else {
            targetRects = [defaultCitationFlashRect(for: page)]
        }

        for rect in targetRects {
            let annotation = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            annotation.color = NSColor.controlAccentColor.withAlphaComponent(0.32)
            annotation.userName = PDFAnnotationEngine.flashHighlightOwner
            page.addAnnotation(annotation)
        }

        flashClearTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1200))
            } catch {
                return
            }
            self?.clearFlashAnnotations()
        }
    }

    private func defaultCitationFlashRect(for page: PDFPage) -> CGRect {
        let bounds = page.bounds(for: .cropBox)
        let barHeight: CGFloat = min(28, bounds.height * 0.08)
        return CGRect(
            x: bounds.minX + 16,
            y: bounds.maxY - barHeight - 16,
            width: max(bounds.width - 32, 40),
            height: barHeight
        )
    }

    private func clearFlashAnnotations() {
        guard let doc = pdfView?.document ?? document else { return }
        for pageIndex in 0..<doc.pageCount {
            guard let page = doc.page(at: pageIndex) else { continue }
            let flashes = page.annotations.filter { $0.userName == PDFAnnotationEngine.flashHighlightOwner }
            for annotation in flashes {
                page.removeAnnotation(annotation)
            }
        }
    }
}
