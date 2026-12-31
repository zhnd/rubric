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
            nsView.applyPaperTheme(navigator.paperTheme)
        }
        nsView.continuousMarkupTool = navigator.markupTool
        nsView.customUndoManager = navigator.annotationController.undoManager
        nsView.applyDisplayLayout(navigator.displayLayout, displaysAsBook: navigator.displaysAsBook)
        nsView.applyPaperTheme(navigator.paperTheme)
    }

    static func dismantleNSView(_ nsView: RubricNSView, coordinator: Coordinator) {
        coordinator.stopObserving()
        nsView.onContextAction = nil
        nsView.onAnnotationContextAction = nil
        nsView.onBlankContextAction = nil
        nsView.isCurrentPageBookmarkedProvider = nil
        nsView.selectionHasOverlappingMarkup = nil
        nsView.onPlainDragStateChanged = nil
        nsView.onCtrlTranslateSelection = nil
        nsView.onCtrlHoverWord = nil
        nsView.onPointerDismissTransientUI = nil
        nsView.onContinuousSelectionMarkup = nil
        nsView.onContinuousNotePlacement = nil
        nsView.onAnnotationClicked = nil
        nsView.customUndoManager = nil
        nsView.document = nil
        coordinator.detach(pdfView: nsView)
    }

    private func wireCallbacks(on pdfView: RubricNSView) {
        pdfView.onContextAction = { [weak pdfView] action in
            guard let pdfView else { return }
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
        pdfView.onPlainDragStateChanged = { [weak pdfView] isDragging in
            if isDragging {
                navigator.selectionContext = nil
            } else if let pdfView {
                navigator.refreshSelectionContext(from: pdfView)
            }
        }
        pdfView.onCtrlTranslateSelection = { [weak pdfView] selection in
            guard let pdfView else { return }
            if let context = navigator.buildSelectionContext(from: selection, in: pdfView) {
                navigator.selectionContext = context
                navigator.clearCtrlHoverHighlight()
                onCtrlTranslate(context, false)
            }
        }
        pdfView.onCtrlHoverWord = { [weak pdfView] selection in
            guard let pdfView else { return }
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
        private let observerBag = ObserverTokenBag()

        init(navigator: PDFNavigator) {
            self.navigator = navigator
            super.init()
        }

        func stopObserving() {
            observerBag.removeAll()
            observerBag.replaceDebounceTask(nil)
        }

        func detach(pdfView: RubricNSView) {
            if navigator.pdfView === pdfView {
                navigator.pdfView = nil
            }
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

            observerBag.replace(with: [selToken, pageToken, scaleToken])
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
