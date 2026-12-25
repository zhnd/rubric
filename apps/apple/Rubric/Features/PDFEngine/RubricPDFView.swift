import AppKit
import PDFKit
import SwiftUI

struct RubricPDFView: NSViewRepresentable {
    let navigator: PDFNavigator
    let document: PDFDocument?
    let isCurrentPageBookmarked: Bool
    let onAction: (PDFSelectionAction, PDFSelectionContext) -> Void
    let onCtrlTranslate: (PDFSelectionContext, Bool) -> Void
    let onDismissTransientUI: () -> Void
    let onAnnotationEditRequested: (PDFAnnotation, PDFPage, CGRect) -> Void
    let onAnnotationContextAction: (PDFAnnotation, PDFPage, AnnotationContextMenuAction) -> Void
    let onBlankContextAction: (BlankPDFContextAction, PDFPage?, CGPoint?, CGRect?) -> Void
    let onContinuousSelectionMarkup: (PDFSelection) -> Void
    let onContinuousNotePlacement: (PDFPage, CGPoint, CGRect) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(navigator: navigator)
    }

    func makeNSView(context: Context) -> RubricNSView {
        let pdfView = RubricNSView()
        pdfView.autoScales = true
        pdfView.displayMode = navigator.displayLayout.pdfDisplayMode
        pdfView.displaysAsBook = navigator.displaysAsBook
        pdfView.displaysPageBreaks = true
        pdfView.pageShadowsEnabled = true
        wireCallbacks(on: pdfView)
        navigator.onSelectionAction = onAction
        navigator.attach(pdfView: pdfView)
        context.coordinator.observe(pdfView: pdfView)
        return pdfView
    }

    func updateNSView(_ nsView: RubricNSView, context: Context) {
        wireCallbacks(on: nsView)
        navigator.onSelectionAction = onAction
        navigator.attach(pdfView: nsView)
        if let document, nsView.document !== document {
            nsView.document = document
            navigator.document = document
            nsView.applyPaperTheme(navigator.paperTheme)
        }
        nsView.continuousMarkupTool = navigator.markupTool
        nsView.customUndoManager = navigator.annotationController.undoManager
        nsView.applyDisplayLayout(navigator.displayLayout, displaysAsBook: navigator.displaysAsBook)
        nsView.applyPaperTheme(navigator.paperTheme)
    }

    private func wireCallbacks(on pdfView: RubricNSView) {
        pdfView.onContextAction = { action in
            navigator.refreshSelectionContext(from: pdfView)
            if let selection = navigator.selectionContext {
                onAction(action, selection)
            }
        }
        pdfView.onAnnotationContextAction = onAnnotationContextAction
        pdfView.onBlankContextAction = onBlankContextAction
        pdfView.isCurrentPageBookmarkedProvider = { isCurrentPageBookmarked }
        pdfView.selectionHasOverlappingMarkup = { selection in
            navigator.annotationController.hasTextMarkupOverlapping(selection)
        }
        pdfView.onPlainDragStateChanged = { isDragging in
            if isDragging {
                navigator.selectionContext = nil
            } else {
                navigator.refreshSelectionContext(from: pdfView)
            }
        }
        pdfView.onCtrlTranslateSelection = { selection in
            if let context = navigator.buildSelectionContext(from: selection, in: pdfView) {
                navigator.selectionContext = context
                navigator.clearCtrlHoverHighlight()
                onCtrlTranslate(context, false)
            }
        }
        pdfView.onCtrlHoverWord = { selection in
            if let context = navigator.buildSelectionContext(from: selection, in: pdfView) {
                navigator.showCtrlHoverHighlight(page: context.page, rects: context.pageRects)
                onCtrlTranslate(context, true)
            }
        }
        pdfView.onPointerDismissTransientUI = {
            navigator.clearCtrlHoverHighlight()
            onDismissTransientUI()
        }
        pdfView.onContinuousSelectionMarkup = onContinuousSelectionMarkup
        pdfView.onContinuousNotePlacement = onContinuousNotePlacement
        pdfView.onAnnotationClicked = onAnnotationEditRequested
    }

    @MainActor
    final class Coordinator: NSObject {
        private let navigator: PDFNavigator
        private let observerBag = PDFObserverBag()

        init(navigator: PDFNavigator) {
            self.navigator = navigator
            super.init()
        }

        func observe(pdfView: RubricNSView) {
            let center = NotificationCenter.default

            let selToken = center.addObserver(
                forName: Notification.Name.PDFViewSelectionChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.scheduleSelectionRefresh(for: pdfView)
                }
            }

            let pageToken = center.addObserver(
                forName: Notification.Name.PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.navigator.updateViewportState(from: pdfView)
                    self.navigator.refreshSelectionContext(from: pdfView)
                }
            }

            let scaleToken = center.addObserver(
                forName: Notification.Name.PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.navigator.updateViewportState(from: pdfView)
                    self.navigator.refreshSelectionContext(from: pdfView)
                }
            }

            observerBag.setTokens([selToken, pageToken, scaleToken])
        }

        private func scheduleSelectionRefresh(for pdfView: RubricNSView) {
            if pdfView.isPlainDragging {
                navigator.selectionContext = nil
                return
            }
            let task = Task { @MainActor [weak self, weak pdfView] in
                do {
                    try await Task.sleep(for: .milliseconds(120))
                } catch {
                    return
                }
                guard let self, let pdfView, !pdfView.isPlainDragging else { return }
                self.navigator.refreshSelectionContext(from: pdfView)
            }
            observerBag.replaceDebounceTask(task)
        }
    }
}

private final class PDFObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []
    private var debounceTask: Task<Void, Never>?

    func setTokens(_ newTokens: [NSObjectProtocol]) {
        lock.lock()
        let old = tokens
        tokens = newTokens
        lock.unlock()
        for token in old {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func replaceDebounceTask(_ task: Task<Void, Never>) {
        lock.lock()
        let old = debounceTask
        debounceTask = task
        lock.unlock()
        old?.cancel()
    }

    deinit {
        lock.lock()
        let currentTokens = tokens
        let currentTask = debounceTask
        tokens = []
        debounceTask = nil
        lock.unlock()
        currentTask?.cancel()
        for token in currentTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
