import AppKit
import OSLog
import PDFKit
import SwiftData
import SwiftUI

@MainActor
private final class ConversationCallbackBox {
    var onBound: (@MainActor (String) -> Void)?
    var onCleared: (@MainActor () -> Void)?
}

@Observable
@MainActor
final class ReaderWindowCoordinator {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ReaderWindowCoordinator")

    let navigator: PDFNavigator
    let dictionaryService: DictionaryLookupService
    let translationCoordinator: TranslationCoordinator
    let adapter: A2ALocalAgyAdapter
    let bridgeController: WebBridgeController

    private let callbackBox = ConversationCallbackBox()

    var annotationController: PDFAnnotationController {
        navigator.annotationController
    }

    var onConversationBound: (@MainActor (String) -> Void)? {
        get { callbackBox.onBound }
        set { callbackBox.onBound = newValue }
    }

    var onConversationCleared: (@MainActor () -> Void)? {
        get { callbackBox.onCleared }
        set { callbackBox.onCleared = newValue }
    }

    init() {
        let nav = PDFNavigator()
        self.navigator = nav
        self.dictionaryService = DictionaryLookupService()
        self.translationCoordinator = TranslationCoordinator()

        let box = self.callbackBox
        let adapter = A2ALocalAgyAdapter(
            configProvider: {
                await MainActor.run {
                    RubricSettingsStore.shared.makeLocalAgyConfig()
                }
            },
            onConversationBound: { _, agyConvId in
                await MainActor.run {
                    box.onBound?(agyConvId)
                }
            },
            onConversationCleared: { _ in
                await MainActor.run {
                    box.onCleared?()
                }
            }
        )
        self.adapter = adapter
        self.bridgeController = WebBridgeController(navigator: nav, adapter: adapter)
    }

    // MARK: - Settings & Persistence Binding

    func applyUserSettingsDefaults() {
        let settings = RubricSettingsStore.shared
        navigator.displayLayout = settings.displayLayout
        navigator.displaysAsBook = settings.displaysAsBook
        navigator.paperTheme = settings.paperTheme
        navigator.markupTool = PDFMarkupToolState(
            continuousEnabled: false,
            kind: settings.preferredMarkupKind,
            color: settings.preferredMarkupColor
        )
    }

    func bindPersistence(to record: DocumentRecord, modelContext: ModelContext) {
        weak let nav = navigator
        weak let bridge = bridgeController
        let adapter = self.adapter

        navigator.onPageOrScaleChanged = { [weak record] pageIndex, scaleFactor in
            guard let record else { return }
            record.lastPageIndex = pageIndex
            record.lastScaleFactor = scaleFactor
            record.lastOpenedAt = .now
            do {
                try modelContext.save()
            } catch {
                Self.logger.error("Failed saving reading progress: \(error.localizedDescription, privacy: .public)")
            }
            let oneBased = pageIndex + 1
            Task {
                await adapter.updateActiveDocumentCurrentPage(oneBased)
            }
        }

        onConversationBound = { [weak record] agyConversationId in
            guard let record else { return }
            record.a2aContextId = agyConversationId
            do {
                try modelContext.save()
            } catch {
                Self.logger.error("Failed persisting a2aContextId: \(error.localizedDescription, privacy: .public)")
            }
            let total = max(nav?.pageCount ?? 0, record.pageCount, 1)
            let page = CoordinateMapper.clampOneBasedPage(nav?.currentPage ?? 1, pageCount: total)
            bridge?.updateDocument(
                DocumentMetadata(
                    docId: record.id.uuidString,
                    title: record.title,
                    pageCount: total,
                    currentPage: page,
                    a2aContextId: record.a2aContextId
                )
            )
        }

        onConversationCleared = { [weak record] in
            guard let record else { return }
            record.a2aContextId = nil
            do {
                try modelContext.save()
            } catch {
                Self.logger.error("Failed clearing stale a2aContextId: \(error.localizedDescription, privacy: .public)")
            }
            let total = max(nav?.pageCount ?? 0, record.pageCount, 1)
            let page = CoordinateMapper.clampOneBasedPage(nav?.currentPage ?? 1, pageCount: total)
            bridge?.updateDocument(
                DocumentMetadata(
                    docId: record.id.uuidString,
                    title: record.title,
                    pageCount: total,
                    currentPage: page,
                    a2aContextId: record.a2aContextId
                )
            )
        }
    }

    func makeMetadata(for record: DocumentRecord) -> DocumentMetadata {
        let total = max(navigator.pageCount, record.pageCount, 1)
        let page = CoordinateMapper.clampOneBasedPage(navigator.currentPage, pageCount: total)
        return DocumentMetadata(
            docId: record.id.uuidString,
            title: record.title,
            pageCount: total,
            currentPage: page,
            a2aContextId: record.a2aContextId
        )
    }

    func teardown() {
        annotationController.flushPendingSaveSync()
        onConversationBound = nil
        onConversationCleared = nil
        navigator.onPageOrScaleChanged = nil
        let controller = bridgeController
        Task { @MainActor in
            await controller.teardown()
        }
    }

    // MARK: - Reading Display & Markup Commands

    func selectMarkupTool(kind: PDFMarkupKind, color: PDFMarkupColor, enableContinuous: Bool? = nil) {
        navigator.selectMarkupTool(kind: kind, color: color, enableContinuous: enableContinuous)
        RubricSettingsStore.shared.preferredMarkupKind = kind
        RubricSettingsStore.shared.preferredMarkupColor = color
    }

    /// Preview behavior: if text is selected, immediately apply/toggle markup; otherwise toggle continuous mode.
    func handleToolbarMarkupPrimaryClick() {
        let tool = navigator.markupTool
        if navigator.hasActiveTextSelection {
            let targetKind = tool.kind.isTextMarkup ? tool.kind : .highlight
            _ = navigator.applyMarkupToCurrentSelection(
                kind: targetKind,
                color: tool.color,
                allowToggleRemoval: true
            )
        } else {
            navigator.toggleContinuousMarkup()
        }
    }

    /// Preview dropdown behavior: if text is selected, immediately apply chosen style/color; otherwise activate tool.
    func applyOrSelectToolbarMarkup(kind: PDFMarkupKind, color: PDFMarkupColor) {
        if navigator.hasActiveTextSelection {
            selectMarkupTool(kind: kind, color: color, enableContinuous: false)
            _ = navigator.applyMarkupToCurrentSelection(
                kind: kind,
                color: color,
                allowToggleRemoval: true
            )
        } else {
            selectMarkupTool(kind: kind, color: color, enableContinuous: true)
        }
    }

    func applyShortcutMarkup(_ kind: PDFMarkupKind) {
        let color = navigator.markupTool.color
        if navigator.hasActiveTextSelection {
            _ = navigator.applyMarkupToCurrentSelection(
                kind: kind,
                color: color,
                allowToggleRemoval: true
            )
        } else if navigator.markupTool.continuousEnabled && navigator.markupTool.kind == kind {
            navigator.toggleContinuousMarkup()
        } else {
            selectMarkupTool(kind: kind, color: color, enableContinuous: true)
        }
    }

    func applyDisplayLayout(_ layout: PDFDisplayLayout) {
        navigator.setDisplayLayout(layout)
        RubricSettingsStore.shared.displayLayout = layout
    }

    func setDisplaysAsBook(_ enabled: Bool) {
        navigator.setDisplaysAsBook(enabled)
        RubricSettingsStore.shared.displaysAsBook = enabled
    }

    func toggleDisplaysAsBook() {
        setDisplaysAsBook(!navigator.displaysAsBook)
    }

    func applyPaperTheme(_ theme: PDFPaperTheme) {
        navigator.setPaperTheme(theme)
        RubricSettingsStore.shared.paperTheme = theme
    }

    func dismissTranslationPopover() {
        navigator.clearCtrlHoverHighlight()
        translationCoordinator.dismiss()
    }
}

struct WindowLifecycleObserver: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void
    let onWillCloseOrTerminate: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onWindowAttached: onWindowAttached,
            onWillCloseOrTerminate: onWillCloseOrTerminate
        )
    }

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        view.onWindowChange = { window in
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        context.coordinator.onWindowAttached = onWindowAttached
        context.coordinator.onWillCloseOrTerminate = onWillCloseOrTerminate
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    static func dismantleNSView(_ nsView: ObserverNSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverNSView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onWindowAttached: (NSWindow) -> Void
        var onWillCloseOrTerminate: () -> Void
        private weak var observedWindow: NSWindow?
        private var tokens: [NSObjectProtocol] = []

        init(
            onWindowAttached: @escaping (NSWindow) -> Void,
            onWillCloseOrTerminate: @escaping () -> Void
        ) {
            self.onWindowAttached = onWindowAttached
            self.onWillCloseOrTerminate = onWillCloseOrTerminate
        }

        func attach(to window: NSWindow?) {
            guard window !== observedWindow else { return }
            removeObservers()
            observedWindow = window
            guard let window else { return }

            onWindowAttached(window)

            let center = NotificationCenter.default
            let closeToken = center.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onWillCloseOrTerminate()
                }
            }
            let terminateToken = center.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onWillCloseOrTerminate()
                }
            }
            tokens = [closeToken, terminateToken]
        }

        func detach() {
            removeObservers()
            observedWindow = nil
        }

        private func removeObservers() {
            let center = NotificationCenter.default
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
        }

        nonisolated deinit {
            // Note: tokens are cleared on main actor when window detaches or app terminates.
        }
    }
}
