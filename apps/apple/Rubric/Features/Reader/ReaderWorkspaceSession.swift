import Foundation
import Observation
import PDFKit
import SwiftData

/// Per-document observable session state shared across the single persistent
/// `NavigationSplitView`'s sidebar, detail canvas, and inspector panes.
@MainActor
@Observable
final class ReaderWorkspaceSession {
    let documentID: UUID
    let coordinator: ReaderWindowCoordinator
    private let loader: ReaderDocumentSessionLoader

    var documentRecord: DocumentRecord?
    var pdfDocument: PDFDocument?
    var bookmarks: [BookmarkRecord] = []
    var missingFilePath: String?
    var loadErrorMessage: String?

    var sidebarTab: ReaderSidebarTab = .thumbnails
    var isGoToPagePresented: Bool = false
    var activeExportRequest: ReaderExportRequest?
    var isExportPresented: Bool = false
    var isRelocatePickerPresented: Bool = false

    private var loadedDocumentID: UUID?

    init(
        documentID: UUID,
        coordinator: ReaderWindowCoordinator? = nil,
        loader: ReaderDocumentSessionLoader = .live
    ) {
        self.documentID = documentID
        self.coordinator = coordinator ?? ReaderWindowCoordinator()
        self.loader = loader
    }

    var annotationController: PDFAnnotationController {
        coordinator.annotationController
    }

    var searchController: ReaderSearchController {
        coordinator.searchController
    }

    var isCurrentPageBookmarked: Bool {
        let currentZeroIndex = max(coordinator.navigator.currentPage - 1, 0)
        return bookmarks.contains { $0.pageIndex == currentZeroIndex }
    }

    var navigationTitle: String {
        documentRecord?.title ?? "Rubric 阅读器"
    }

    var pageSubtitle: String {
        let total = max(coordinator.navigator.pageCount, documentRecord?.pageCount ?? 0)
        guard total > 0 else { return "" }
        let dirtyTag = annotationController.hasUnsavedChanges ? " • 未保存" : ""
        return "页码：\(coordinator.navigator.currentPage)/\(total)\(dirtyTag)"
    }

    func loadDocumentIfNeeded(modelContext: ModelContext) async {
        guard loadedDocumentID != documentID else { return }
        loadedDocumentID = documentID
        coordinator.applyUserSettingsDefaults()

        switch loader.load(documentID: documentID, modelContext: modelContext) {
        case .loaded(let session):
            documentRecord = session.record
            pdfDocument = session.pdfDocument
            bookmarks = session.bookmarks
            missingFilePath = nil
            loadErrorMessage = nil
            await coordinator.activateSession(session, modelContext: modelContext)

        case .missingFile(let record, let lastKnownPath):
            documentRecord = record
            pdfDocument = nil
            missingFilePath = lastKnownPath
            loadErrorMessage = nil

        case .failed(let record, let message):
            documentRecord = record
            pdfDocument = nil
            missingFilePath = nil
            loadErrorMessage = message
        }
    }

    func reloadAfterRelocation(modelContext: ModelContext) async {
        missingFilePath = nil
        loadedDocumentID = nil
        await loadDocumentIfNeeded(modelContext: modelContext)
    }

    func toggleCurrentPageBookmark(modelContext: ModelContext) {
        guard let record = documentRecord else { return }
        let zeroIndex = max(coordinator.navigator.currentPage - 1, 0)
        if let toast = ReaderBookmarkService.toggleBookmark(
            documentID: record.id,
            pageIndex: zeroIndex,
            outlineItems: coordinator.navigator.outlineItems,
            bookmarks: &bookmarks,
            modelContext: modelContext
        ) {
            annotationController.showTemporaryStatus(toast)
        }
    }

    func saveAnnotationsNow() {
        Task { @MainActor in
            await annotationController.saveNow(showToast: true)
        }
    }

    func syncUndoManager(_ manager: UndoManager?) {
        guard let manager else { return }
        annotationController.updateUndoManager(manager)
        coordinator.navigator.pdfView?.customUndoManager = manager
    }

    func exportMarkdownNotes() {
        guard let record = documentRecord else { return }
        activeExportRequest = ReaderExportService.makeMarkdownExportRequest(
            record: record,
            annotationController: annotationController
        )
        isExportPresented = true
    }

    func exportAnnotatedPDF() {
        guard let record = documentRecord else { return }
        switch ReaderExportService.makeAnnotatedPDFExportRequest(
            record: record,
            annotationController: annotationController
        ) {
        case .success(let request):
            activeExportRequest = request
            isExportPresented = true
        case .failure(let error):
            annotationController.lastSaveError = "导出 PDF 副本失败：\(error.localizedDescription)"
        }
    }

    func relocateMissingDocument() {
        guard documentRecord != nil else { return }
        isRelocatePickerPresented = true
    }

    func enqueueQuoteForAgent(text: String, page: Int, rects: [[Double]], mode: QuoteMode) {
        coordinator.bridgeController.enqueueQuote(
            AttachQuotePayload(text: text, page: page, rects: rects, mode: mode)
        )
    }

    func teardown() {
        coordinator.teardown()
    }
}
