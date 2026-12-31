import AppKit
import Observation
import PDFKit
import SwiftData
import SwiftUI
import Translation
import UniformTypeIdentifiers

/// Per-document observable session state shared across the single persistent
/// `NavigationSplitView`'s sidebar, detail canvas, and inspector panes.
@MainActor
@Observable
final class ReaderWorkspaceSession {
    let documentID: UUID
    let coordinator = ReaderWindowCoordinator()

    var documentRecord: DocumentRecord?
    var pdfDocument: PDFDocument?
    var bookmarks: [BookmarkRecord] = []
    var missingFilePath: String?
    var loadErrorMessage: String?

    var sidebarTab: ReaderSidebarTab = .thumbnails
    var isGoToPagePresented: Bool = false
    var activeExportRequest: ReaderExportRequest?
    var isRelocatePickerPresented: Bool = false

    private var loadedDocumentID: UUID?

    init(documentID: UUID) {
        self.documentID = documentID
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

        switch ReaderDocumentSessionLoader.live.load(documentID: documentID, modelContext: modelContext) {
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
    }

    func exportAnnotatedPDF() {
        guard let record = documentRecord else { return }
        switch ReaderExportService.makeAnnotatedPDFExportRequest(
            record: record,
            annotationController: annotationController
        ) {
        case .success(let request):
            activeExportRequest = request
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

struct ReaderDetailView: View {
    @Bindable var session: ReaderWorkspaceSession
    let isSidebarHidden: Bool
    @Binding var isInspectorPresented: Bool
    let onReturnToLibrary: () -> Void
    let onHideSidebar: () -> Void
    let onToggleSidebar: () -> Void
    let onSelectSidebarTab: (ReaderSidebarTab) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.undoManager) private var undoManager

    @FocusState private var isSearchFieldFocused: Bool

    private var coordinator: ReaderWindowCoordinator {
        session.coordinator
    }

    private var annotationController: PDFAnnotationController {
        session.annotationController
    }

    private var searchController: ReaderSearchController {
        session.searchController
    }

    var body: some View {
        centerReaderContent
            .overlay(alignment: .top) {
                Divider()
            }
            .navigationTitle(session.navigationTitle)
            .navigationSubtitle(session.pageSubtitle)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .toolbar {
                ReaderToolbarContent(
                    navigator: coordinator.navigator,
                    annotationController: annotationController,
                    isSidebarHidden: isSidebarHidden,
                    selectedSidebarTab: session.sidebarTab,
                    isCurrentPageBookmarked: session.isCurrentPageBookmarked,
                    isSearchPresented: searchController.isPresented,
                    onReturnToLibrary: onReturnToLibrary,
                    onHideSidebar: onHideSidebar,
                    onSelectSidebarTab: onSelectSidebarTab,
                    onToggleBookmark: { session.toggleCurrentPageBookmark(modelContext: modelContext) },
                    onToggleSearch: {
                        if searchController.isPresented { dismissSearchBar() } else { presentAndFocusSearchBar() }
                    },
                    onMarkupPrimaryClick: { coordinator.handleToolbarMarkupPrimaryClick() },
                    onSelectMarkup: { kind, color in
                        coordinator.applyOrSelectToolbarMarkup(kind: kind, color: color)
                    },
                    onSelectDisplayLayout: { coordinator.applyDisplayLayout($0) },
                    onSetDisplaysAsBook: { coordinator.setDisplaysAsBook($0) },
                    onSelectPaperTheme: { coordinator.applyPaperTheme($0) },
                    onOpenGoToPage: { session.isGoToPagePresented = true },
                    onSaveAnnotations: { session.saveAnnotationsNow() },
                    onExportMarkdown: { session.exportMarkdownNotes() },
                    onExportAnnotatedPDF: { session.exportAnnotatedPDF() }
                )
            }
            .onAppear {
                session.syncUndoManager(undoManager)
            }
            .onChange(of: undoManager) { _, newUndoManager in
                session.syncUndoManager(newUndoManager)
            }
            .fileExporter(
                isPresented: Binding(
                    get: { session.activeExportRequest != nil },
                    set: { if !$0 { session.activeExportRequest = nil } }
                ),
                document: session.activeExportRequest?.document,
                contentType: session.activeExportRequest?.contentType ?? .plainText,
                defaultFilename: session.activeExportRequest?.defaultFilename ?? "rubric-export"
            ) { result in
                let successMessage = session.activeExportRequest?.successStatusMessage
                session.activeExportRequest = nil
                switch result {
                case .success:
                    if let successMessage {
                        annotationController.showTemporaryStatus(successMessage)
                    }
                case .failure(let error):
                    annotationController.lastSaveError = "导出失败：\(error.localizedDescription)"
                }
            }
            .fileImporter(
                isPresented: $session.isRelocatePickerPresented,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                guard let record = session.documentRecord else { return }
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    switch ReaderExportService.relocateMissingDocument(record: record, to: url, modelContext: modelContext) {
                    case .success(let relocated) where relocated:
                        Task { await session.reloadAfterRelocation(modelContext: modelContext) }
                    case .success:
                        break
                    case .failure(let error):
                        session.loadErrorMessage = error.localizedDescription
                    }
                case .failure(let error):
                    session.loadErrorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $session.isGoToPagePresented) {
                GoToPageSheet(
                    currentPage: coordinator.navigator.currentPage,
                    pageCount: max(coordinator.navigator.pageCount, session.documentRecord?.pageCount ?? 1),
                    onGoToPage: { targetPage in
                        session.isGoToPagePresented = false
                        _ = coordinator.navigator.jumpTo(page: targetPage, rects: nil, flash: true, recordHistory: true)
                    },
                    onCancel: { session.isGoToPagePresented = false }
                )
            }
            .focusedSceneValue(\.readerCommands, makeReaderCommands())
            .translationTask(
                coordinator.translationCoordinator.configuration,
                action: TranslationCoordinator.makeTranslationAction(coordinator: coordinator.translationCoordinator)
            )
            .task(id: session.documentID) {
                await session.loadDocumentIfNeeded(modelContext: modelContext)
            }
            .onKeyPress(.escape, action: handleEscapeKey)
            .onChange(of: coordinator.translationCoordinator.isPresented) { _, presented in
                if !presented {
                    coordinator.navigator.clearCtrlHoverHighlight()
                }
            }
            .onChange(of: colorScheme) { _, newScheme in
                coordinator.bridgeController.updateTheme(
                    colorScheme: newScheme == .dark ? .dark : .light,
                    accentHex: NSColor.controlAccentColor.rubricHexString
                )
            }
            .onDisappear {
                session.teardown()
            }
    }

    // MARK: - Center Edge-to-Edge PDF Canvas

    private var centerReaderContent: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let pdfDocument = session.pdfDocument {
                    RubricPDFView(
                        navigator: coordinator.navigator,
                        document: pdfDocument,
                        isCurrentPageBookmarked: session.isCurrentPageBookmarked,
                        onAction: handleSelectionAction,
                        onCtrlTranslate: { selection, _ in handleCtrlTranslate(selection) },
                        onDismissTransientUI: {
                            coordinator.dismissTranslationPopover()
                            annotationController.dismissEdit()
                        },
                        onAnnotationEditRequested: { annotation, _, anchorRect in
                            coordinator.dismissTranslationPopover()
                            coordinator.navigator.clearSelection()
                            annotationController.presentEdit(for: annotation, anchorRect: anchorRect)
                        },
                        onAnnotationContextAction: handleAnnotationContextAction,
                        onBlankContextAction: handleBlankContextAction,
                        onContinuousSelectionMarkup: { selection in
                            let tool = coordinator.navigator.markupTool
                            guard tool.kind.isTextMarkup else { return }
                            _ = annotationController.addMarkup(
                                for: selection,
                                kind: tool.kind,
                                color: tool.color,
                                allowToggleRemoval: false
                            )
                            coordinator.navigator.clearSelection()
                        },
                        onContinuousNotePlacement: { page, pagePoint, anchorRect in
                            let color = coordinator.navigator.markupTool.color
                            if let item = annotationController.addStickyNote(on: page, at: pagePoint, color: color),
                               let annotation = annotationController.annotation(for: item.id) {
                                annotationController.presentEdit(for: annotation, anchorRect: anchorRect)
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let missingFilePath = session.missingFilePath {
                    ReaderMissingFileView(
                        lastKnownPath: missingFilePath,
                        onRelocate: { session.relocateMissingDocument() }
                    )
                } else if let loadErrorMessage = session.loadErrorMessage {
                    ContentUnavailableView(
                        "无法打开 PDF",
                        systemImage: "exclamationmark.triangle",
                        description: Text(loadErrorMessage)
                    )
                } else {
                    ProgressView("正在载入 PDF…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if searchController.isPresented {
                    @Bindable var search = searchController
                    PDFSearchOverlayView(
                        query: $search.query,
                        caseSensitive: $search.caseSensitive,
                        showResultsList: $search.isResultsExpanded,
                        matches: search.matches,
                        activeIndex: search.activeIndex,
                        isFocused: $isSearchFieldFocused,
                        onQueryChanged: { search.handleQueryChanged() },
                        onNext: { search.step(delta: 1) },
                        onPrevious: { search.step(delta: -1) },
                        onSelectMatch: { search.selectMatch(at: $0) },
                        onDismiss: dismissSearchBar
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 12)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                ReaderFloatingOverlays(
                    coordinator: coordinator,
                    hasDocument: session.pdfDocument != nil,
                    containerSize: proxy.size,
                    onSelectionAction: handleSelectionAction,
                    onSendQuoteToAgent: sendQuoteToAgent
                )

                ReaderStatusBannerOverlay(annotationController: annotationController)
            }
        }
    }

    // MARK: - Commands & User Actions

    private func makeReaderCommands() -> ReaderCommandActions {
        ReaderCommandActions(
            returnToLibrary: { onReturnToLibrary() },
            toggleSearch: { presentAndFocusSearchBar() },
            findNext: { searchController.step(delta: 1) },
            findPrevious: { searchController.step(delta: -1) },
            zoomIn: { coordinator.navigator.zoomIn() },
            zoomOut: { coordinator.navigator.zoomOut() },
            actualSize: { coordinator.navigator.setActualSize() },
            zoomToFit: { coordinator.navigator.zoomToFit() },
            setDisplayLayout: { coordinator.applyDisplayLayout($0) },
            toggleDisplaysAsBook: { coordinator.toggleDisplaysAsBook() },
            openGoToPage: { session.isGoToPagePresented = true },
            goBackHistory: { _ = coordinator.navigator.goBack() },
            goForwardHistory: { _ = coordinator.navigator.goForward() },
            toggleBookmark: { session.toggleCurrentPageBookmark(modelContext: modelContext) },
            applyHighlight: { coordinator.applyShortcutMarkup(.highlight) },
            applyUnderline: { coordinator.applyShortcutMarkup(.underline) },
            applyStrikeOut: { coordinator.applyShortcutMarkup(.strikeOut) },
            saveAnnotations: { session.saveAnnotationsNow() },
            exportMarkdownNotes: { session.exportMarkdownNotes() },
            exportAnnotatedPDF: { session.exportAnnotatedPDF() },
            toggleSidebar: { onToggleSidebar() },
            toggleInspector: { isInspectorPresented.toggle() },
            translateSelection: { translateCurrentSelection() }
        )
    }

    private func handleEscapeKey() -> KeyPress.Result {
        if searchController.isPresented {
            dismissSearchBar()
            return .handled
        }
        return coordinator.dismissHighestPriorityOverlay() ? .handled : .ignored
    }

    private func handleSelectionAction(_ action: PDFSelectionAction, _ selection: PDFSelectionContext) {
        switch action {
        case .lookup:
            coordinator.translationCoordinator.showDictionaryLookup(
                for: selection,
                dictionaryService: coordinator.dictionaryService,
                targetLanguageIdentifier: coordinator.settings.targetLanguageIdentifier,
                modelContext: modelContext
            )
        case .translate:
            coordinator.translationCoordinator.translateSelection(
                selection,
                targetLanguageIdentifier: coordinator.settings.targetLanguageIdentifier,
                modelContext: modelContext,
                dictionaryService: coordinator.dictionaryService,
                trigger: .manualBar
            )
        case .askAgent:
            sendQuoteToAgent(text: selection.cleanedText, page: selection.page, rects: selection.pageRects, mode: .ask)
        case .deepTranslate:
            sendQuoteToAgent(text: selection.cleanedText, page: selection.page, rects: selection.pageRects, mode: .deepTranslate)
        case .explain:
            sendQuoteToAgent(text: selection.cleanedText, page: selection.page, rects: selection.pageRects, mode: .explain)
        case .markup(let kind, let color):
            coordinator.selectMarkupTool(kind: kind, color: color)
            _ = coordinator.navigator.applyMarkupToCurrentSelection(kind: kind, color: color)
        case .removeMarkup:
            coordinator.navigator.removeMarkupInCurrentSelection()
        case .addNote(let color):
            coordinator.selectMarkupTool(kind: .highlight, color: color)
            _ = coordinator.navigator.applyMarkupToCurrentSelection(kind: .highlight, color: color, openEditAfter: true)
        case .copy:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(selection.cleanedText, forType: .string)
        }
    }

    private func handleAnnotationContextAction(
        _ annotation: PDFAnnotation,
        on page: PDFPage,
        action: AnnotationContextMenuAction
    ) {
        if annotationController.id(for: annotation) == nil {
            annotationController.refreshItems()
        }
        guard let id = annotationController.id(for: annotation),
              let item = annotationController.item(for: id) else {
            return
        }
        switch action {
        case .edit:
            let anchor = coordinator.navigator.anchorViewRect(for: item)
            annotationController.presentEdit(for: annotation, anchorRect: anchor)
        case .changeColor(let color):
            annotationController.changeColor(of: id, to: color)
        case .changeKind(let kind):
            annotationController.changeKind(of: id, to: kind)
        case .sendToAgent:
            sendQuoteToAgent(text: item.agentContextText(), page: item.page, rects: item.pageRects, mode: .ask)
        case .delete:
            annotationController.deleteAnnotation(id: id)
        }
    }

    private func handleBlankContextAction(
        _ action: BlankPDFContextAction,
        page: PDFPage?,
        pagePoint: CGPoint?,
        anchorRect: CGRect?
    ) {
        switch action {
        case .zoomIn: coordinator.navigator.zoomIn()
        case .zoomOut: coordinator.navigator.zoomOut()
        case .actualSize: coordinator.navigator.setActualSize()
        case .zoomToFit: coordinator.navigator.zoomToFit()
        case .displayLayout(let layout): coordinator.applyDisplayLayout(layout)
        case .addStickyNote:
            guard let page, let pagePoint else { return }
            let color = coordinator.navigator.markupTool.color
            if let item = annotationController.addStickyNote(on: page, at: pagePoint, color: color),
               let annotation = annotationController.annotation(for: item.id) {
                let rect = anchorRect ?? coordinator.navigator.anchorViewRect(for: item)
                annotationController.presentEdit(for: annotation, anchorRect: rect)
            }
        case .toggleBookmark: session.toggleCurrentPageBookmark(modelContext: modelContext)
        }
    }

    private func handleCtrlTranslate(_ selection: PDFSelectionContext) {
        annotationController.dismissEdit()
        coordinator.translationCoordinator.translateSelection(
            selection,
            targetLanguageIdentifier: coordinator.settings.targetLanguageIdentifier,
            modelContext: modelContext,
            dictionaryService: coordinator.dictionaryService,
            trigger: .ctrlMouse
        )
    }

    private func sendQuoteToAgent(text: String, page: Int, rects: [[Double]], mode: QuoteMode) {
        isInspectorPresented = true
        session.enqueueQuoteForAgent(text: text, page: page, rects: rects, mode: mode)
    }

    private func translateCurrentSelection() {
        if let selection = coordinator.navigator.selectionContext {
            handleSelectionAction(.translate, selection)
        }
    }

    private func presentAndFocusSearchBar() {
        withAnimation(.easeOut(duration: 0.14)) { searchController.present() }
        Task { @MainActor in isSearchFieldFocused = true }
    }

    private func dismissSearchBar() {
        isSearchFieldFocused = false
        withAnimation(.easeIn(duration: 0.12)) {
            searchController.dismiss()
        }
    }
}
