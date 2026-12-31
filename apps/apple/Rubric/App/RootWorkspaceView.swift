import AppKit
import SwiftData
import SwiftUI

@MainActor
private final class WorkspaceWindowReferenceBox {
    weak var window: NSWindow?
    var currentDocumentID: UUID?
}

/// Single persistent `NavigationSplitView` root for the window.
///
/// Keeping one `NavigationSplitView` for the lifetime of the `NSWindow` prevents
/// macOS AppKit's `NSToolbar` / `sidebarTrackingSeparator` and sidebar safe-area
/// insets from breaking when switching between Library and Reader modes.
struct RootWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Query(sort: \DocumentRecord.lastOpenedAt, order: .reverse) private var documents: [DocumentRecord]

    @State private var workspaceID = UUID()
    @State private var windowRefBox = WorkspaceWindowReferenceBox()
    @State private var readerSession: ReaderWorkspaceSession?
    @State private var externalOpenErrorMessage: String?
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isInspectorPresented: Bool = false

    @State private var libraryFilter: LibraryFilter = .all
    @State private var librarySortOrder: LibrarySortOrder = .lastOpened
    @State private var libraryViewMode: LibraryViewMode = .grid
    @State private var librarySearchQuery: String = ""
    @State private var hasHandledUITestLaunch: Bool = false

    private var isInReader: Bool {
        readerSession != nil
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(
                    min: isInReader ? 200 : 185,
                    ideal: isInReader ? 236 : 208,
                    max: isInReader ? 340 : 250
                )
                .toolbar(removing: isInReader ? .sidebarToggle : nil)
                .toolbar {
                    if let session = readerSession, columnVisibility != .detailOnly {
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
                                selectedTab: session.sidebarTab,
                                displayLayout: session.coordinator.navigator.displayLayout,
                                onHideSidebar: {
                                    withAnimation { columnVisibility = .detailOnly }
                                },
                                onSelectSidebarTab: { selectReaderSidebarTab($0, in: session) },
                                onSelectDisplayLayout: { session.coordinator.applyDisplayLayout($0) }
                            )
                        }
                    }
                }
        } detail: {
            if let session = readerSession {
                ReaderDetailView(
                    session: session,
                    isSidebarHidden: columnVisibility == .detailOnly,
                    isInspectorPresented: $isInspectorPresented,
                    onReturnToLibrary: returnToLibrary,
                    onHideSidebar: {
                        withAnimation { columnVisibility = .detailOnly }
                    },
                    onToggleSidebar: toggleSidebarVisibility,
                    onSelectSidebarTab: { selectReaderSidebarTab($0, in: session) }
                )
                .id(session.documentID)
            } else {
                LibraryView(
                    documents: documents,
                    selectedFilter: $libraryFilter,
                    sortOrder: $librarySortOrder,
                    viewMode: $libraryViewMode,
                    searchQuery: $librarySearchQuery,
                    hasHandledUITestLaunch: $hasHandledUITestLaunch,
                    onOpenDocument: openDocument
                )
            }
        }
        .inspector(isPresented: $isInspectorPresented) {
            if let session = readerSession {
                ReaderInspectorView(bridgeController: session.coordinator.bridgeController)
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
            } else {
                Color.clear
                    .inspectorColumnWidth(min: 340, ideal: 400, max: 560)
            }
        }
        .overlay(alignment: .bottom) {
            if let externalOpenErrorMessage {
                RubricErrorBanner(message: externalOpenErrorMessage) {
                    self.externalOpenErrorMessage = nil
                }
            }
        }
        .background(
            WindowLifecycleObserver(
                onWindowAttached: { window in
                    windowRefBox.window = window
                    applyWindowTitlebarStyle(to: window)
                    registerWithExternalDocumentRouter()
                },
                onWindowUpdated: { window in
                    windowRefBox.window = window
                    applyWindowTitlebarStyle(to: window)
                },
                onWillCloseOrTerminate: {
                    readerSession?.teardown()
                    ExternalDocumentRouter.shared.unregisterWindow(id: workspaceID)
                }
            )
            .frame(width: 0, height: 0)
        )
        .onAppear {
            ExternalDocumentRouter.shared.setOpenWorkspaceWindowAction {
                openWindow(id: RubricSceneID.main)
            }
            registerWithExternalDocumentRouter()
        }
        .onDisappear {
            ExternalDocumentRouter.shared.unregisterWindow(id: workspaceID)
        }
        .frame(minWidth: 880, minHeight: 580)
    }

    @ViewBuilder
    private var sidebarContent: some View {
        if let session = readerSession {
            @Bindable var bindableSession = session
            ReaderSidebarView(
                selectedTab: $bindableSession.sidebarTab,
                document: session.pdfDocument,
                outlineItems: session.coordinator.navigator.outlineItems,
                currentPage: session.coordinator.navigator.currentPage,
                annotationItems: session.annotationController.items,
                bookmarks: session.bookmarks,
                isCurrentPageBookmarked: session.isCurrentPageBookmarked,
                onJumpToPage: { page, rects, flash in
                    _ = session.coordinator.navigator.jumpTo(page: page, rects: rects, flash: flash, recordHistory: true)
                },
                onEditAnnotation: { item in
                    session.coordinator.navigator.presentEditPopover(for: item)
                },
                onDeleteAnnotation: { id in
                    session.annotationController.deleteAnnotation(id: id)
                },
                onSendAnnotationToAgent: { item in
                    isInspectorPresented = true
                    session.enqueueQuoteForAgent(
                        text: item.agentContextText(),
                        page: item.page,
                        rects: item.pageRects,
                        mode: .ask
                    )
                },
                onSummarizeAnnotationsWithAgent: { items in
                    let title = session.documentRecord?.title ?? "当前文档"
                    let prompt = ReadingNotesMarkdownExporter.buildAgentSummaryPrompt(title: title, items: items)
                    let firstPage = items.first?.page ?? session.coordinator.navigator.currentPage
                    isInspectorPresented = true
                    session.enqueueQuoteForAgent(text: prompt, page: firstPage, rects: [], mode: .ask)
                },
                onToggleCurrentBookmark: {
                    session.toggleCurrentPageBookmark(modelContext: modelContext)
                },
                onRenameBookmark: { bookmark, newTitle in
                    ReaderBookmarkService.renameBookmark(bookmark, to: newTitle, modelContext: modelContext)
                },
                onDeleteBookmark: { bookmark in
                    ReaderBookmarkService.deleteBookmark(bookmark, bookmarks: &session.bookmarks, modelContext: modelContext)
                }
            )
            .id(session.documentID)
        } else {
            LibrarySidebarView(
                selectedFilter: $libraryFilter,
                documents: documents
            )
        }
    }

    private func registerWithExternalDocumentRouter() {
        let box = windowRefBox
        let target = WorkspaceWindowTarget(
            id: workspaceID,
            currentDocumentID: { box.currentDocumentID },
            isKeyWindow: { box.window?.isKeyWindow ?? false },
            isMainWindow: { box.window?.isMainWindow ?? false },
            windowOrderingIndex: {
                guard let window = box.window else { return nil }
                return NSApp.orderedWindows.firstIndex(where: { $0 === window })
            },
            focusWindow: {
                guard let window = box.window else { return }
                if window.isMiniaturized {
                    window.deminiaturize(nil)
                }
                window.makeKeyAndOrderFront(nil)
            },
            openDocument: { documentID in
                openDocument(documentID)
            },
            showError: { message in
                externalOpenErrorMessage = message
            }
        )
        ExternalDocumentRouter.shared.registerWindow(target)
    }

    private func openDocument(_ documentID: UUID) {
        externalOpenErrorMessage = nil
        if readerSession?.documentID == documentID {
            windowRefBox.currentDocumentID = documentID
            return
        }
        readerSession?.teardown()
        isInspectorPresented = false
        readerSession = ReaderWorkspaceSession(documentID: documentID)
        windowRefBox.currentDocumentID = documentID
    }

    private func returnToLibrary() {
        readerSession?.teardown()
        isInspectorPresented = false
        readerSession = nil
        windowRefBox.currentDocumentID = nil
    }

    private func toggleSidebarVisibility() {
        withAnimation {
            columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
        }
    }

    private func selectReaderSidebarTab(_ tab: ReaderSidebarTab, in session: ReaderWorkspaceSession) {
        session.sidebarTab = tab
        if columnVisibility == .detailOnly {
            withAnimation {
                columnVisibility = .all
            }
        }
    }

    private func applyWindowTitlebarStyle(to window: NSWindow) {
        let desired: NSTitlebarSeparatorStyle = isInReader ? .none : .automatic
        if window.titlebarSeparatorStyle != desired {
            window.titlebarSeparatorStyle = desired
        }
    }
}
