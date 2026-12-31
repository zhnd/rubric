import AppKit
import Foundation
import OSLog
import SwiftData

enum RubricSceneID {
    static let main = "rubric.workspace.main"
}

enum ExternalOpenOutcome: Equatable, Sendable {
    case document(UUID)
    case error(String)
}

@MainActor
struct WorkspaceWindowTarget {
    let id: UUID
    let currentDocumentID: () -> UUID?
    let isKeyWindow: () -> Bool
    let isMainWindow: () -> Bool
    let windowOrderingIndex: () -> Int?
    let focusWindow: () -> Void
    let openDocument: (UUID) -> Void
    let showError: (String) -> Void
}

@MainActor
final class ExternalDocumentRouter {
    static let shared = ExternalDocumentRouter()

    private static let logger = Logger(subsystem: "dev.rubric.app", category: "ExternalDocumentRouter")

    private let importDocument: @MainActor (URL, ModelContext) throws -> DocumentRecord
    private let activateApp: @MainActor () -> Void
    private let scheduleDeferredCheck: @MainActor (@escaping @MainActor () -> Void) -> Void

    private var modelContextProvider: (@MainActor () -> ModelContext)?
    private var openWorkspaceWindowAction: (@MainActor () -> Void)?
    private var hasFinishedLaunching: Bool = false
    private var registeredWindows: [WorkspaceWindowTarget] = []
    private var pendingRawURLs: [URL] = []
    private var pendingOutcome: ExternalOpenOutcome?
    private var postLaunchCheckScheduled: Bool = false

    init(
        importDocument: @escaping @MainActor (URL, ModelContext) throws -> DocumentRecord = { url, context in
            try DocumentImporter.importDocument(from: url, modelContext: context)
        },
        activateApp: @escaping @MainActor () -> Void = {
            NSApp.activate()
        },
        scheduleDeferredCheck: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { work in
            Task { @MainActor in
                await Task.yield()
                work()
            }
        }
    ) {
        self.importDocument = importDocument
        self.activateApp = activateApp
        self.scheduleDeferredCheck = scheduleDeferredCheck
    }

    var hasPendingOutcome: Bool {
        pendingOutcome != nil
    }

    var registeredWindowCount: Int {
        registeredWindows.count
    }

    func configure(modelContextProvider: @escaping @MainActor () -> ModelContext) {
        self.modelContextProvider = modelContextProvider
        if !pendingRawURLs.isEmpty {
            let queued = pendingRawURLs
            pendingRawURLs.removeAll()
            handleExternalURLs(queued)
        }
    }

    func setOpenWorkspaceWindowAction(_ action: @escaping @MainActor () -> Void) {
        openWorkspaceWindowAction = action
    }

    func markDidFinishLaunching() {
        hasFinishedLaunching = true
        scheduleWindowOpenIfPending()
    }

    func registerWindow(_ target: WorkspaceWindowTarget) {
        if let existingIndex = registeredWindows.firstIndex(where: { $0.id == target.id }) {
            registeredWindows[existingIndex] = target
        } else {
            registeredWindows.append(target)
        }

        if let outcome = pendingOutcome {
            pendingOutcome = nil
            deliver(outcome, to: target)
        }
    }

    func unregisterWindow(id: UUID) {
        registeredWindows.removeAll { $0.id == id }
    }

    func handleExternalURLs(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else {
            Self.logger.debug("Ignored non-file external URLs: \(urls.count)")
            return
        }

        guard let modelContextProvider else {
            pendingRawURLs.append(contentsOf: fileURLs)
            Self.logger.info("Buffered \(fileURLs.count) external file URL(s) until ModelContext is configured")
            return
        }

        let modelContext = modelContextProvider()
        var lastImportedDocumentID: UUID?
        var lastErrorMessage: String?

        for rawURL in fileURLs {
            let standardized = rawURL.standardizedFileURL
            guard standardized.pathExtension.lowercased() == "pdf" else {
                let message = "仅支持打开 PDF 文档：\(standardized.lastPathComponent)"
                Self.logger.warning("Rejected non-PDF external file: \(standardized.path, privacy: .public)")
                lastErrorMessage = message
                continue
            }

            do {
                let record = try importDocument(standardized, modelContext)
                lastImportedDocumentID = record.id
                Self.logger.info("Prepared external PDF \(standardized.lastPathComponent, privacy: .public) as document \(record.id.uuidString, privacy: .public)")
            } catch {
                Self.logger.error("Failed importing external PDF \(standardized.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                lastErrorMessage = error.localizedDescription
            }
        }

        if let documentID = lastImportedDocumentID {
            dispatch(.document(documentID))
        } else if let errorMessage = lastErrorMessage {
            dispatch(.error(errorMessage))
        }
    }

    private func dispatch(_ outcome: ExternalOpenOutcome) {
        if case .document(let documentID) = outcome,
           let alreadyOpenTarget = registeredWindows.first(where: { $0.currentDocumentID() == documentID }) {
            Self.logger.info("Focusing existing window already showing document \(documentID.uuidString, privacy: .public)")
            alreadyOpenTarget.focusWindow()
            activateApp()
            return
        }

        if let reusableTarget = selectReuseWindow() {
            Self.logger.info("Reusing existing workspace window \(reusableTarget.id.uuidString, privacy: .public)")
            deliver(outcome, to: reusableTarget)
            return
        }

        pendingOutcome = outcome
        if hasFinishedLaunching {
            openWindowIfStillPending()
        } else {
            scheduleWindowOpenIfPending()
        }
    }

    private func deliver(_ outcome: ExternalOpenOutcome, to target: WorkspaceWindowTarget) {
        target.focusWindow()
        activateApp()
        switch outcome {
        case .document(let documentID):
            target.openDocument(documentID)
        case .error(let message):
            target.showError(message)
        }
    }

    private func selectReuseWindow() -> WorkspaceWindowTarget? {
        if let keyTarget = registeredWindows.first(where: { $0.isKeyWindow() }) {
            return keyTarget
        }
        if let mainTarget = registeredWindows.first(where: { $0.isMainWindow() }) {
            return mainTarget
        }
        let orderedCandidate = registeredWindows
            .compactMap { target -> (WorkspaceWindowTarget, Int)? in
                guard let index = target.windowOrderingIndex() else { return nil }
                return (target, index)
            }
            .min(by: { $0.1 < $1.1 })?
            .0
        return orderedCandidate ?? registeredWindows.last
    }

    private func scheduleWindowOpenIfPending() {
        guard hasFinishedLaunching,
              pendingOutcome != nil,
              registeredWindows.isEmpty,
              !postLaunchCheckScheduled else {
            return
        }
        postLaunchCheckScheduled = true
        scheduleDeferredCheck { [weak self] in
            guard let self else { return }
            self.postLaunchCheckScheduled = false
            self.openWindowIfStillPending()
        }
    }

    private func openWindowIfStillPending() {
        guard pendingOutcome != nil, registeredWindows.isEmpty else {
            return
        }
        guard let openWorkspaceWindowAction else {
            Self.logger.error("No openWorkspaceWindowAction registered to materialize pending external open")
            return
        }
        Self.logger.info("Opening workspace window for pending external PDF request")
        openWorkspaceWindowAction()
        activateApp()
    }
}

@MainActor
final class RubricAppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: "dev.rubric.app", category: "RubricAppDelegate")

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.logger.debug("Application did finish launching")
        ExternalDocumentRouter.shared.markDidFinishLaunching()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.logger.info("Received \(urls.count) external URL(s) from macOS")
        ExternalDocumentRouter.shared.handleExternalURLs(urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Self.logger.info("Application will terminate; cleaning up active agy child processes")
        ActiveAgyProcessRegistry.shared.terminateAllImmediately()
    }
}
