import AppKit
import OSLog
import PDFKit
import SwiftData
import SwiftUI
import Translation

struct ReaderWorkspaceView: View {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderWorkspaceView")

    let documentID: UUID?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme

    @State private var coordinator = ReaderWindowCoordinator()
    @State private var documentRecord: DocumentRecord?
    @State private var pdfDocument: PDFDocument?
    @State private var bookmarks: [BookmarkRecord] = []
    @State private var missingFilePath: String?
    @State private var loadErrorMessage: String?

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var sidebarTab: ReaderSidebarTab = .thumbnails
    @State private var isInspectorPresented: Bool = false
    @State private var isSearchPresented: Bool = false
    @State private var isSearchCaseSensitive: Bool = false
    @State private var isSearchResultsExpanded: Bool = false
    @State private var isGoToPagePresented: Bool = false
    @State private var searchInput: String = ""
    @State private var activeSearchIndex: Int = 0
    @FocusState private var isSearchFieldFocused: Bool
    @State private var loadedDocumentID: UUID?

    private var annotationController: PDFAnnotationController {
        coordinator.annotationController
    }

    private var isCurrentPageBookmarked: Bool {
        let currentZeroIndex = max(coordinator.navigator.currentPage - 1, 0)
        return bookmarks.contains { $0.pageIndex == currentZeroIndex }
    }

    private var pageSubtitle: String {
        let total = max(coordinator.navigator.pageCount, documentRecord?.pageCount ?? 0)
        guard total > 0 else { return "" }
        let dirtyTag = annotationController.hasUnsavedChanges ? " • 未保存" : ""
        return "页码：\(coordinator.navigator.currentPage)/\(total)\(dirtyTag)"
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ReaderSidebarView(
                selectedTab: $sidebarTab,
                document: pdfDocument,
                outlineItems: coordinator.navigator.outlineItems,
                currentPage: coordinator.navigator.currentPage,
                annotationItems: annotationController.items,
                bookmarks: bookmarks,
                isCurrentPageBookmarked: isCurrentPageBookmarked,
                onJumpToPage: { page, rects, flash in
                    _ = coordinator.navigator.jumpTo(page: page, rects: rects, flash: flash, recordHistory: true)
                },
                onEditAnnotation: { item in
                    coordinator.navigator.presentEditPopover(for: item)
                },
                onDeleteAnnotation: { id in
                    annotationController.deleteAnnotation(id: id)
                },
                onSendAnnotationToAgent: { item in
                    sendQuoteToAgent(text: item.agentContextText(), page: item.page, rects: item.pageRects, mode: .ask)
                },
                onSummarizeAnnotationsWithAgent: { items in
                    let title = documentRecord?.title ?? "当前文档"
                    let prompt = ReadingNotesMarkdownExporter.buildAgentSummaryPrompt(title: title, items: items)
                    let firstPage = items.first?.page ?? coordinator.navigator.currentPage
                    sendQuoteToAgent(text: prompt, page: firstPage, rects: [], mode: .ask)
                },
                onToggleCurrentBookmark: toggleCurrentPageBookmark,
                onRenameBookmark: { bookmark, newTitle in
                    ReaderBookmarkService.renameBookmark(bookmark, to: newTitle, modelContext: modelContext)
                },
                onDeleteBookmark: { bookmark in
                    ReaderBookmarkService.deleteBookmark(bookmark, bookmarks: &bookmarks, modelContext: modelContext)
                }
            )
            .navigationSplitViewColumnWidth(min: 200, ideal: 236, max: 340)
            .toolbar(removing: .sidebarToggle)
            .toolbar {
                if columnVisibility != .detailOnly {
                    if #available(macOS 26.0, *) {
                        ToolbarSpacer(.flexible)
                    } else {
                        ToolbarItem(placement: .automatic) {
                            Spacer()
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ReaderSidebarViewMenu(
                            isSidebarHidden: false,
                            selectedTab: sidebarTab,
                            displayLayout: coordinator.navigator.displayLayout,
                            onHideSidebar: {
                                withAnimation { columnVisibility = .detailOnly }
                            },
                            onSelectSidebarTab: selectSidebarTab,
                            onSelectDisplayLayout: { coordinator.applyDisplayLayout($0) }
                        )
                    }
                }
            }
        } detail: {
            centerReaderContent
                .navigationTitle(documentRecord?.title ?? "Rubric 阅读器")
                .navigationSubtitle(pageSubtitle)
                .toolbar {
                    ReaderToolbarContent(
                        navigator: coordinator.navigator,
                        annotationController: annotationController,
                        colorScheme: colorScheme,
                        isSidebarHidden: columnVisibility == .detailOnly,
                        selectedSidebarTab: sidebarTab,
                        isCurrentPageBookmarked: isCurrentPageBookmarked,
                        isSearchPresented: isSearchPresented,
                        onHideSidebar: {
                            withAnimation { columnVisibility = .detailOnly }
                        },
                        onSelectSidebarTab: selectSidebarTab,
                        onToggleBookmark: toggleCurrentPageBookmark,
                        onToggleSearch: {
                            if isSearchPresented { dismissSearchBar() } else { presentAndFocusSearchBar() }
                        },
                        onMarkupPrimaryClick: { coordinator.handleToolbarMarkupPrimaryClick() },
                        onSelectMarkup: { kind, color in
                            coordinator.applyOrSelectToolbarMarkup(kind: kind, color: color)
                        },
                        onSelectDisplayLayout: { coordinator.applyDisplayLayout($0) },
                        onSetDisplaysAsBook: { coordinator.setDisplaysAsBook($0) },
                        onSelectPaperTheme: { coordinator.applyPaperTheme($0) },
                        onOpenGoToPage: { isGoToPagePresented = true },
                        onSaveAnnotations: saveAnnotationsNow,
                        onExportMarkdown: exportMarkdownNotes,
                        onExportAnnotatedPDF: exportAnnotatedPDF
                    )
                }
        }
        .inspector(isPresented: $isInspectorPresented) {
            ReaderInspectorView(bridgeController: coordinator.bridgeController)
                .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
                .toolbar {
                    if isInspectorPresented {
                        if #available(macOS 26.0, *) {
                            ToolbarSpacer(.flexible)
                        } else {
                            ToolbarItem(placement: .automatic) {
                                Spacer()
                            }
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Label("Agent 助手", systemImage: "sparkles")
                        }
                        .tint(isInspectorPresented ? Color.accentColor : nil)
                        .help("切换 Agent 助手 (⌥⌘I)")
                    }
                }
        }
        .background(
            WindowLifecycleObserver(
                onWindowAttached: { window in
                    if let windowUndo = window.undoManager {
                        annotationController.updateUndoManager(windowUndo)
                        coordinator.navigator.pdfView?.customUndoManager = windowUndo
                    }
                },
                onWillCloseOrTerminate: {
                    annotationController.flushPendingSaveSync()
                }
            )
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $isGoToPagePresented) {
            GoToPageSheet(
                currentPage: coordinator.navigator.currentPage,
                pageCount: max(coordinator.navigator.pageCount, documentRecord?.pageCount ?? 1),
                onGoToPage: { targetPage in
                    isGoToPagePresented = false
                    _ = coordinator.navigator.jumpTo(page: targetPage, rects: nil, flash: true, recordHistory: true)
                },
                onCancel: { isGoToPagePresented = false }
            )
        }
        .focusedSceneValue(\.readerCommands, makeReaderCommands())
        .translationTask(
            coordinator.translationCoordinator.configuration,
            action: TranslationCoordinator.makeTranslationAction(coordinator: coordinator.translationCoordinator)
        )
        .task(id: documentID) {
            await loadDocumentIfNeeded()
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
            coordinator.teardown()
        }
    }

    // MARK: - Center Edge-to-Edge PDF Canvas

    private var centerReaderContent: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let pdfDocument {
                    RubricPDFView(
                        navigator: coordinator.navigator,
                        document: pdfDocument,
                        isCurrentPageBookmarked: isCurrentPageBookmarked,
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
                } else if let missingFilePath {
                    ReaderMissingFileView(lastKnownPath: missingFilePath, onRelocate: relocateMissingDocument)
                } else if let loadErrorMessage {
                    ContentUnavailableView(
                        "无法打开 PDF",
                        systemImage: "exclamationmark.triangle",
                        description: Text(loadErrorMessage)
                    )
                } else {
                    ProgressView("正在载入 PDF…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if isSearchPresented {
                    PDFSearchOverlayView(
                        query: $searchInput,
                        caseSensitive: $isSearchCaseSensitive,
                        showResultsList: $isSearchResultsExpanded,
                        matches: coordinator.navigator.searchMatches,
                        activeIndex: activeSearchIndex,
                        isFocused: $isSearchFieldFocused,
                        onQueryChanged: handleSearchQueryChanged,
                        onNext: { stepSearchMatch(delta: 1) },
                        onPrevious: { stepSearchMatch(delta: -1) },
                        onSelectMatch: { jumpToSearchMatch(at: $0) },
                        onDismiss: dismissSearchBar
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 12)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                ReaderFloatingOverlays(
                    coordinator: coordinator,
                    hasDocument: pdfDocument != nil,
                    containerSize: proxy.size,
                    onSelectionAction: handleSelectionAction,
                    onSendQuoteToAgent: sendQuoteToAgent
                )

                ReaderStatusBannerOverlay(annotationController: annotationController)
            }
        }
    }

    // MARK: - Document Loading & Commands

    private func loadDocumentIfNeeded() async {
        guard let documentID, loadedDocumentID != documentID else { return }
        loadedDocumentID = documentID
        coordinator.applyUserSettingsDefaults()

        do {
            let descriptor = FetchDescriptor<DocumentRecord>(predicate: #Predicate { $0.id == documentID })
            guard let record = try modelContext.fetch(descriptor).first else {
                loadErrorMessage = "文库中找不到该文档记录。"
                return
            }

            documentRecord = record
            coordinator.bindPersistence(to: record, modelContext: modelContext)

            switch DocumentImporter.resolveURL(for: record, modelContext: modelContext) {
            case .success(let fileURL):
                missingFilePath = nil
                guard let pdfDoc = PDFDocument(url: fileURL) else {
                    loadErrorMessage = "无法解析 PDF 文件：\(fileURL.lastPathComponent)"
                    return
                }
                pdfDocument = pdfDoc
                loadErrorMessage = nil

                do {
                    let migrated = try PDFAnnotationEngine.migrateLegacyAnnotationsIfNeeded(
                        document: pdfDoc,
                        documentRecord: record,
                        fileURL: fileURL,
                        modelContext: modelContext
                    )
                    if migrated > 0 {
                        annotationController.showTemporaryStatus("已迁移 \(migrated) 条旧版高亮至标准 PDF")
                    }
                } catch {
                    Self.logger.error("Legacy annotation migration failed: \(error.localizedDescription, privacy: .public)")
                    annotationController.lastSaveError = "旧版高亮迁移失败：\(error.localizedDescription)"
                }

                annotationController.configure(
                    document: pdfDoc,
                    fileURL: fileURL,
                    documentRecord: record,
                    modelContext: modelContext
                )
                bookmarks = ReaderBookmarkService.loadBookmarks(for: documentID, modelContext: modelContext)
                coordinator.navigator.load(
                    document: pdfDoc,
                    initialPageIndex: record.lastPageIndex,
                    initialScaleFactor: record.lastScaleFactor
                )

                await coordinator.adapter.setActiveDocumentContext(
                    documentId: record.id.uuidString,
                    agyConversationId: record.a2aContextId
                )
                if let docSnapshot = coordinator.navigator.makeDocumentContextSnapshot(
                    documentId: record.id.uuidString,
                    title: record.title,
                    filePath: fileURL.path
                ) {
                    await coordinator.adapter.setActiveDocumentSnapshot(docSnapshot)
                }
                coordinator.bridgeController.updateDocument(coordinator.makeMetadata(for: record))

            case .failure(let err):
                if case .fileMissing(let lastKnownPath) = err {
                    missingFilePath = lastKnownPath
                } else {
                    loadErrorMessage = err.localizedDescription
                }
            }
        } catch {
            loadErrorMessage = error.localizedDescription
        }
    }

    private func makeReaderCommands() -> ReaderCommandActions {
        ReaderCommandActions(
            toggleSearch: { presentAndFocusSearchBar() },
            findNext: { stepSearchMatch(delta: 1) },
            findPrevious: { stepSearchMatch(delta: -1) },
            zoomIn: { coordinator.navigator.zoomIn() },
            zoomOut: { coordinator.navigator.zoomOut() },
            actualSize: { coordinator.navigator.setActualSize() },
            zoomToFit: { coordinator.navigator.zoomToFit() },
            setDisplayLayout: { coordinator.applyDisplayLayout($0) },
            toggleDisplaysAsBook: { coordinator.toggleDisplaysAsBook() },
            openGoToPage: { isGoToPagePresented = true },
            goBackHistory: { _ = coordinator.navigator.goBack() },
            goForwardHistory: { _ = coordinator.navigator.goForward() },
            toggleBookmark: { toggleCurrentPageBookmark() },
            applyHighlight: { coordinator.applyShortcutMarkup(.highlight) },
            applyUnderline: { coordinator.applyShortcutMarkup(.underline) },
            applyStrikeOut: { coordinator.applyShortcutMarkup(.strikeOut) },
            saveAnnotations: { saveAnnotationsNow() },
            exportMarkdownNotes: { exportMarkdownNotes() },
            exportAnnotatedPDF: { exportAnnotatedPDF() },
            toggleSidebar: { toggleSidebarVisibility() },
            toggleInspector: { isInspectorPresented.toggle() },
            translateSelection: { translateCurrentSelection() }
        )
    }

    // MARK: - User Actions

    private func handleEscapeKey() -> KeyPress.Result {
        if isSearchPresented {
            dismissSearchBar()
            return .handled
        }
        if annotationController.activeEdit != nil {
            annotationController.dismissEdit()
            return .handled
        }
        if coordinator.translationCoordinator.isPresented {
            coordinator.dismissTranslationPopover()
            return .handled
        }
        if coordinator.navigator.markupTool.continuousEnabled {
            coordinator.navigator.toggleContinuousMarkup()
            return .handled
        }
        return .ignored
    }

    private func handleSelectionAction(_ action: PDFSelectionAction, _ selection: PDFSelectionContext) {
        switch action {
        case .lookup:
            coordinator.translationCoordinator.showDictionaryLookup(
                for: selection,
                dictionaryService: coordinator.dictionaryService,
                targetLanguageIdentifier: RubricSettingsStore.shared.targetLanguageIdentifier,
                modelContext: modelContext
            )
        case .translate:
            coordinator.translationCoordinator.translateSelection(
                selection,
                targetLanguageIdentifier: RubricSettingsStore.shared.targetLanguageIdentifier,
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
        case .toggleBookmark: toggleCurrentPageBookmark()
        }
    }

    private func handleCtrlTranslate(_ selection: PDFSelectionContext) {
        annotationController.dismissEdit()
        coordinator.translationCoordinator.translateSelection(
            selection,
            targetLanguageIdentifier: RubricSettingsStore.shared.targetLanguageIdentifier,
            modelContext: modelContext,
            dictionaryService: coordinator.dictionaryService,
            trigger: .ctrlMouse
        )
    }

    private func toggleCurrentPageBookmark() {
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

    private func saveAnnotationsNow() {
        Task { @MainActor in
            await annotationController.saveNow(showToast: true)
        }
    }

    private func exportMarkdownNotes() {
        guard let record = documentRecord else { return }
        ReaderExportService.exportMarkdownNotes(record: record, annotationController: annotationController)
    }

    private func exportAnnotatedPDF() {
        guard let record = documentRecord else { return }
        ReaderExportService.exportAnnotatedPDF(record: record, annotationController: annotationController)
    }

    private func relocateMissingDocument() {
        guard let record = documentRecord else { return }
        switch ReaderExportService.relocateMissingDocument(record: record, modelContext: modelContext) {
        case .success(let relocated) where relocated:
            missingFilePath = nil
            loadedDocumentID = nil
            Task { await loadDocumentIfNeeded() }
        case .success:
            break
        case .failure(let error):
            loadErrorMessage = error.localizedDescription
        }
    }

    private func sendQuoteToAgent(text: String, page: Int, rects: [[Double]], mode: QuoteMode) {
        isInspectorPresented = true
        coordinator.bridgeController.enqueueQuote(
            AttachQuotePayload(text: text, page: page, rects: rects, mode: mode)
        )
    }

    private func translateCurrentSelection() {
        if let selection = coordinator.navigator.selectionContext {
            handleSelectionAction(.translate, selection)
        }
    }

    private func presentAndFocusSearchBar() {
        withAnimation(.easeOut(duration: 0.14)) { isSearchPresented = true }
        Task { @MainActor in isSearchFieldFocused = true }
    }

    private func dismissSearchBar() {
        isSearchFieldFocused = false
        withAnimation(.easeIn(duration: 0.12)) {
            isSearchPresented = false
            isSearchResultsExpanded = false
        }
        coordinator.navigator.clearSearch()
    }

    private func toggleSidebarVisibility() {
        withAnimation {
            columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
        }
    }

    private func selectSidebarTab(_ tab: ReaderSidebarTab) {
        sidebarTab = tab
        if columnVisibility == .detailOnly {
            withAnimation {
                columnVisibility = .all
            }
        }
    }

    private func handleSearchQueryChanged() {
        if searchInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            coordinator.navigator.clearSearch()
            activeSearchIndex = 0
        } else {
            coordinator.navigator.search(searchInput, caseSensitive: isSearchCaseSensitive)
            activeSearchIndex = 0
            if !coordinator.navigator.searchMatches.isEmpty {
                jumpToSearchMatch(at: 0)
            }
        }
    }

    private func stepSearchMatch(delta: Int) {
        let matches = coordinator.navigator.searchMatches
        guard !matches.isEmpty else { return }
        jumpToSearchMatch(at: (activeSearchIndex + delta + matches.count) % matches.count)
    }

    private func jumpToSearchMatch(at index: Int) {
        let matches = coordinator.navigator.searchMatches
        guard matches.indices.contains(index) else { return }
        activeSearchIndex = index
        let match = matches[index]
        _ = coordinator.navigator.jumpTo(page: match.page, rects: match.rects, flash: true, recordHistory: true)
    }
}
