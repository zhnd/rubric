import AppKit
import PDFKit

final class RubricNSView: PDFView {
    var onContextAction: ((PDFSelectionAction) -> Void)?
    var onAnnotationContextAction: ((PDFAnnotation, PDFPage, AnnotationContextMenuAction) -> Void)?
    var onBlankContextAction: ((BlankPDFContextAction, PDFPage?, CGPoint?, CGRect?) -> Void)?
    var selectionHasOverlappingMarkup: ((PDFSelection) -> Bool)?
    var onCtrlTranslateSelection: ((PDFSelection) -> Void)?
    var onCtrlHoverWord: ((PDFSelection) -> Void)?
    var onPointerDismissTransientUI: (() -> Void)?
    var onPlainDragStateChanged: ((Bool) -> Void)?
    var onContinuousSelectionMarkup: ((PDFSelection) -> Void)?
    var onContinuousNotePlacement: ((PDFPage, CGPoint, CGRect) -> Void)?
    var onAnnotationClicked: ((PDFAnnotation, PDFPage, CGRect) -> Void)?

    var continuousMarkupTool: PDFMarkupToolState = PDFMarkupToolState()
    var customUndoManager: UndoManager?
    var isCurrentPageBookmarkedProvider: (() -> Bool)?
    private(set) var isPlainDragging: Bool = false

    private var appliedLayout: PDFDisplayLayout?
    private var appliedAsBook: Bool?
    private var appliedPaperTheme: PDFPaperTheme?
    private weak var appliedDocumentForTheme: PDFDocument?

    private var hoverTrackingArea: NSTrackingArea?
    private var hoverDebounceTask: Task<Void, Never>?
    private var flagsMonitor: Any?

    private var isCtrlDragging: Bool = false
    private var ctrlDragStartViewPoint: CGPoint = .zero
    private var ctrlDragStartPage: PDFPage?
    private var ctrlDragStartPagePoint: CGPoint = .zero

    private var plainMouseDownViewPoint: CGPoint?
    private var plainMouseDownClickCount: Int = 0

    weak var contextTargetAnnotation: PDFAnnotation?
    weak var contextTargetPage: PDFPage?
    weak var blankContextPage: PDFPage?
    var blankContextPagePoint: CGPoint?
    var blankContextAnchorRect: CGRect?

    override var acceptsFirstResponder: Bool { true }

    override var undoManager: UndoManager? {
        customUndoManager ?? super.undoManager
    }

    func applyDisplayLayout(_ layout: PDFDisplayLayout, displaysAsBook: Bool) {
        guard appliedLayout != layout || appliedAsBook != displaysAsBook else { return }
        appliedLayout = layout
        appliedAsBook = displaysAsBook
        displayMode = layout.pdfDisplayMode
        self.displaysAsBook = displaysAsBook
        displaysPageBreaks = true
        if let theme = appliedPaperTheme {
            appliedPaperTheme = nil
            applyPaperTheme(theme)
        }
    }

    func applyPaperTheme(_ theme: PDFPaperTheme) {
        guard appliedPaperTheme != theme || appliedDocumentForTheme !== document else { return }
        appliedPaperTheme = theme
        appliedDocumentForTheme = document
        backgroundColor = theme.canvasBackgroundColor

        let filters = theme.makeContentFilters()
        if let docView = documentView {
            docView.wantsLayer = true
            docView.contentFilters = filters
            contentFilters = []
        } else {
            wantsLayer = true
            contentFilters = filters
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installFlagsMonitorIfNeeded()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeFlagsMonitor()
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installFlagsMonitorIfNeeded() {
        guard window != nil, flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleModifierFlagsChanged(event)
            }
            return event
        }
    }

    private func removeFlagsMonitor() {
        if let monitor = flagsMonitor {
            NSEvent.removeMonitor(monitor)
            flagsMonitor = nil
        }
    }

    private func handleModifierFlagsChanged(_ event: NSEvent) {
        guard let window, window.isKeyWindow else { return }
        if Self.isPureControlModifier(event.modifierFlags) {
            guard !isCtrlDragging else { return }
            let windowPoint = window.mouseLocationOutsideOfEventStream
            let viewPoint = convert(windowPoint, from: nil)
            if bounds.contains(viewPoint) {
                scheduleCtrlHoverLookup(at: viewPoint)
            }
        } else {
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isCtrlDragging, Self.isPureControlModifier(event.modifierFlags) else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(viewPoint) else { return }
        scheduleCtrlHoverLookup(at: viewPoint)
    }

    override func mouseDown(with event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)

        if Self.isPureControlModifier(event.modifierFlags) {
            hoverDebounceTask?.cancel()
            hoverDebounceTask = nil

            if let page = page(for: viewPoint, nearest: false) {
                isCtrlDragging = true
                ctrlDragStartViewPoint = viewPoint
                ctrlDragStartPage = page
                ctrlDragStartPagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
                return
            }
        }

        if continuousMarkupTool.continuousEnabled,
           continuousMarkupTool.kind == .note,
           let page = page(for: viewPoint, nearest: false) {
            let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
            if let existing = PDFAnnotationEngine.hitTestAnnotation(at: pagePoint, on: page) {
                let anchor = CoordinateMapper.convertToView(existing.bounds, on: page, in: self)
                onAnnotationClicked?(existing, page, anchor)
            } else {
                let noteBounds = PDFAnnotationEngine.clampedStickyNoteBounds(at: pagePoint, on: page)
                let anchor = CoordinateMapper.convertToView(noteBounds, on: page, in: self)
                onContinuousNotePlacement?(page, pagePoint, anchor)
            }
            window?.makeFirstResponder(self)
            return
        }

        // Intercept clicks directly on sticky notes so PDFKit's legacy popup does not collide with our popover.
        if let page = page(for: viewPoint, nearest: false) {
            let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
            if let existing = PDFAnnotationEngine.hitTestAnnotation(at: pagePoint, on: page),
               PDFMarkupKind(pdfAnnotationType: existing.type) == .note {
                onPointerDismissTransientUI?()
                let anchor = CoordinateMapper.convertToView(existing.bounds, on: page, in: self)
                onAnnotationClicked?(existing, page, anchor)
                window?.makeFirstResponder(self)
                return
            }
        }

        plainMouseDownViewPoint = viewPoint
        plainMouseDownClickCount = event.clickCount
        isPlainDragging = false
        onPointerDismissTransientUI?()
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isCtrlDragging {
            let viewPoint = convert(event.locationInWindow, from: nil)
            if let doc = document,
               let startPage = ctrlDragStartPage,
               let endPage = page(for: viewPoint, nearest: true) {
                let endPagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: endPage, in: self)
                if let liveSelection = doc.selection(
                    from: startPage,
                    at: ctrlDragStartPagePoint,
                    to: endPage,
                    at: endPagePoint
                ) {
                    currentSelection = liveSelection
                }
            }
            return
        }
        if !isPlainDragging, plainMouseDownViewPoint != nil {
            isPlainDragging = true
            onPlainDragStateChanged?(true)
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if isCtrlDragging {
            isCtrlDragging = false
            let endViewPoint = convert(event.locationInWindow, from: nil)
            let dragDistance = hypot(
                endViewPoint.x - ctrlDragStartViewPoint.x,
                endViewPoint.y - ctrlDragStartViewPoint.y
            )
            ctrlDragStartPage = nil

            if dragDistance > 4,
               let draggedSelection = currentSelection,
               let text = draggedSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                onCtrlTranslateSelection?(draggedSelection)
                return
            }

            if event.clickCount >= 2,
               let lineSelection = resolveLineSelection(at: endViewPoint) {
                currentSelection = lineSelection
                onCtrlTranslateSelection?(lineSelection)
                return
            }

            if let existing = currentSelection,
               selection(existing, containsViewPoint: endViewPoint),
               let text = existing.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                onCtrlTranslateSelection?(existing)
                return
            }

            if let wordSelection = resolveWordSelection(at: endViewPoint) {
                currentSelection = wordSelection
                onCtrlTranslateSelection?(wordSelection)
            }
            return
        }

        let startViewPoint = plainMouseDownViewPoint
        let clickCount = plainMouseDownClickCount
        let wasPlainDragging = isPlainDragging
        plainMouseDownViewPoint = nil
        plainMouseDownClickCount = 0
        isPlainDragging = false

        super.mouseUp(with: event)

        let endViewPoint = convert(event.locationInWindow, from: nil)
        let dragDistance: CGFloat = startViewPoint.map {
            hypot(endViewPoint.x - $0.x, endViewPoint.y - $0.y)
        } ?? 0

        if continuousMarkupTool.continuousEnabled,
           continuousMarkupTool.kind.isTextMarkup,
           let liveSelection = currentSelection,
           let text = liveSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty,
           (dragDistance > 4 || clickCount >= 2) {
            onContinuousSelectionMarkup?(liveSelection)
            return
        }

        if wasPlainDragging || clickCount >= 2 {
            onPlainDragStateChanged?(false)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if event.type == .leftMouseDown && Self.isPureControlModifier(event.modifierFlags) {
            return nil
        }

        let viewPoint = convert(event.locationInWindow, from: nil)

        if let selection = currentSelection,
           let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty,
           self.selection(selection, containsViewPoint: viewPoint) {
            let hasOverlap = selectionHasOverlappingMarkup?(selection) ?? false
            return buildSelectionContextMenu(hasOverlappingMarkup: hasOverlap)
        }

        if let page = page(for: viewPoint, nearest: false) {
            let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
            if let hit = PDFAnnotationEngine.hitTestAnnotation(at: pagePoint, on: page) {
                return buildAnnotationContextMenu(for: hit, on: page)
            }
            return buildBlankPageContextMenu(on: page, at: pagePoint)
        }

        return buildBlankPageContextMenu(on: nil, at: nil)
    }

    func selection(_ selection: PDFSelection, containsViewPoint viewPoint: CGPoint) -> Bool {
        for page in selection.pages {
            let pageRect = selection.bounds(for: page)
            let viewRect = CoordinateMapper.convertToView(pageRect, on: page, in: self)
            if viewRect.insetBy(dx: -4, dy: -4).contains(viewPoint) {
                return true
            }
        }
        return false
    }

    static func isPureControlModifier(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection([.control, .command, .option])
        return relevant == .control
    }

    private func scheduleCtrlHoverLookup(at viewPoint: CGPoint) {
        hoverDebounceTask?.cancel()
        hoverDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(90))
            } catch {
                return
            }
            guard let self,
                  !self.isCtrlDragging,
                  Self.isPureControlModifier(NSEvent.modifierFlags),
                  let wordSelection = self.resolveWordSelection(at: viewPoint) else {
                return
            }
            self.onCtrlHoverWord?(wordSelection)
        }
    }

    private func resolveWordSelection(at viewPoint: CGPoint) -> PDFSelection? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
        guard let wordSelection = page.selectionForWord(at: pagePoint) else { return nil }
        let wordBounds = wordSelection.bounds(for: page)
        guard wordBounds.width > 0,
              wordBounds.height > 0,
              wordBounds.insetBy(dx: -6, dy: -4).contains(pagePoint) else {
            return nil
        }
        guard let text = wordSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text.contains(where: { $0.isLetter }) else {
            return nil
        }
        return wordSelection
    }

    private func resolveLineSelection(at viewPoint: CGPoint) -> PDFSelection? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        let pagePoint = CoordinateMapper.convertPointToPage(viewPoint, on: page, in: self)
        guard let lineSelection = page.selectionForLine(at: pagePoint) else { return nil }
        let lineBounds = lineSelection.bounds(for: page)
        guard lineBounds.width > 0,
              lineBounds.height > 0,
              lineBounds.insetBy(dx: -6, dy: -4).contains(pagePoint),
              let text = lineSelection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return nil
        }
        return lineSelection
    }
}
