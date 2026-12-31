import Foundation
import PDFKit
import SwiftData
import XCTest
@testable import Rubric

private struct MockExternalImportError: LocalizedError {
    let errorDescription: String?
}

@MainActor
final class ExternalDocumentRouterTests: XCTestCase {
    private func makeInMemoryModelContext() throws -> ModelContext {
        let schema = Schema([
            DocumentRecord.self,
            BookmarkRecord.self,
            AnnotationRecord.self,
            TranslationCache.self,
            AgentEndpoint.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return ModelContext(container)
    }

    private func makeRecord(id: UUID = UUID(), title: String = "Test Paper") -> DocumentRecord {
        DocumentRecord(
            id: id,
            title: title,
            fileURLString: "file:///tmp/\(id.uuidString).pdf",
            bookmarkData: Data(),
            fileHash: "hash-\(id.uuidString)",
            pageCount: 5
        )
    }

    @MainActor
    private final class MockWindow {
        let id = UUID()
        var currentDocumentID: UUID?
        var isKeyWindow = false
        var isMainWindow = false
        var orderingIndex: Int?
        var focusCount = 0
        var openedDocumentIDs: [UUID] = []
        var shownErrors: [String] = []

        func makeTarget() -> WorkspaceWindowTarget {
            WorkspaceWindowTarget(
                id: id,
                currentDocumentID: { self.currentDocumentID },
                isKeyWindow: { self.isKeyWindow },
                isMainWindow: { self.isMainWindow },
                windowOrderingIndex: { self.orderingIndex },
                focusWindow: { self.focusCount += 1 },
                openDocument: { docID in
                    self.currentDocumentID = docID
                    self.openedDocumentIDs.append(docID)
                },
                showError: { message in
                    self.shownErrors.append(message)
                }
            )
        }
    }

    func testColdLaunchQueuesPDFAndOpensDirectlyWhenInitialWindowRegisters() throws {
        let context = try makeInMemoryModelContext()
        let record = makeRecord(title: "Cold Launch Paper")
        var openWindowCallCount = 0
        var activateCount = 0
        var deferredChecks: [@MainActor () -> Void] = []

        let router = ExternalDocumentRouter(
            importDocument: { _, _ in record },
            activateApp: { activateCount += 1 },
            scheduleDeferredCheck: { deferredChecks.append($0) }
        )
        router.configure { context }
        router.setOpenWorkspaceWindowAction { openWindowCallCount += 1 }

        // Simulate macOS delivering open URL during cold launch before initial window attaches.
        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/cold.pdf")])
        router.markDidFinishLaunching()

        XCTAssertTrue(router.hasPendingOutcome)
        XCTAssertEqual(openWindowCallCount, 0)

        // Initial WindowGroup window attaches and registers before deferred fallback fires.
        let window = MockWindow()
        router.registerWindow(window.makeTarget())

        XCTAssertFalse(router.hasPendingOutcome)
        XCTAssertEqual(window.openedDocumentIDs, [record.id])
        XCTAssertEqual(window.focusCount, 1)
        XCTAssertEqual(activateCount, 1)

        // Deferred fallback runs and must NOT open a second window.
        for check in deferredChecks { check() }
        XCTAssertEqual(openWindowCallCount, 0)
    }

    func testColdLaunchOpensOneWindowViaFallbackIfSystemSkippedInitialWindow() throws {
        let context = try makeInMemoryModelContext()
        let record = makeRecord(title: "Fallback Launch Paper")
        var openWindowCallCount = 0
        var deferredChecks: [@MainActor () -> Void] = []

        let router = ExternalDocumentRouter(
            importDocument: { _, _ in record },
            activateApp: {},
            scheduleDeferredCheck: { deferredChecks.append($0) }
        )
        router.configure { context }

        let window = MockWindow()
        router.setOpenWorkspaceWindowAction {
            openWindowCallCount += 1
            router.registerWindow(window.makeTarget())
        }

        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/fallback.pdf")])
        router.markDidFinishLaunching()

        XCTAssertEqual(openWindowCallCount, 0)
        for check in deferredChecks { check() }

        XCTAssertEqual(openWindowCallCount, 1)
        XCTAssertEqual(window.openedDocumentIDs, [record.id])
        XCTAssertFalse(router.hasPendingOutcome)
    }

    func testWarmLaunchReusesExistingKeyWindowWithoutOpeningNewWindow() throws {
        let context = try makeInMemoryModelContext()
        let recordA = makeRecord(title: "Paper A")
        let recordB = makeRecord(title: "Paper B")
        var openWindowCallCount = 0
        var activateCount = 0

        let router = ExternalDocumentRouter(
            importDocument: { url, _ in
                url.lastPathComponent == "a.pdf" ? recordA : recordB
            },
            activateApp: { activateCount += 1 },
            scheduleDeferredCheck: { $0() }
        )
        router.configure { context }
        router.setOpenWorkspaceWindowAction { openWindowCallCount += 1 }
        router.markDidFinishLaunching()

        let window = MockWindow()
        window.isKeyWindow = true
        router.registerWindow(window.makeTarget())

        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/a.pdf")])
        XCTAssertEqual(window.openedDocumentIDs, [recordA.id])
        XCTAssertEqual(openWindowCallCount, 0)
        XCTAssertEqual(activateCount, 1)

        // Opening another PDF reuses the same window and switches document.
        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/b.pdf")])
        XCTAssertEqual(window.openedDocumentIDs, [recordA.id, recordB.id])
        XCTAssertEqual(openWindowCallCount, 0)
        XCTAssertEqual(activateCount, 2)
    }

    func testReopeningAlreadyDisplayedDocumentFocusesWindowWithoutReloading() throws {
        let context = try makeInMemoryModelContext()
        let recordA = makeRecord(title: "Paper A")
        let recordB = makeRecord(title: "Paper B")
        var activateCount = 0

        let router = ExternalDocumentRouter(
            importDocument: { url, _ in
                url.lastPathComponent == "a.pdf" ? recordA : recordB
            },
            activateApp: { activateCount += 1 },
            scheduleDeferredCheck: { $0() }
        )
        router.configure { context }
        router.markDidFinishLaunching()

        let window1 = MockWindow()
        window1.currentDocumentID = recordA.id
        window1.orderingIndex = 1

        let window2 = MockWindow()
        window2.currentDocumentID = recordB.id
        window2.isKeyWindow = true
        window2.orderingIndex = 0

        router.registerWindow(window1.makeTarget())
        router.registerWindow(window2.makeTarget())

        // Opening Paper A focuses window1 directly without reopening or disturbing window2.
        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/a.pdf")])

        XCTAssertEqual(window1.focusCount, 1)
        XCTAssertEqual(window1.openedDocumentIDs, [])
        XCTAssertEqual(window2.focusCount, 0)
        XCTAssertEqual(window2.openedDocumentIDs, [])
        XCTAssertEqual(activateCount, 1)
    }

    func testWarmLaunchWithZeroOpenWindowsOpensSingleWorkspaceWindow() throws {
        let context = try makeInMemoryModelContext()
        let record = makeRecord(title: "Reopened After Close")
        var openWindowCallCount = 0

        let router = ExternalDocumentRouter(
            importDocument: { _, _ in record },
            activateApp: {},
            scheduleDeferredCheck: { $0() }
        )
        router.configure { context }
        router.markDidFinishLaunching()

        let closedWindow = MockWindow()
        router.registerWindow(closedWindow.makeTarget())
        router.unregisterWindow(id: closedWindow.id)
        XCTAssertEqual(router.registeredWindowCount, 0)

        let freshWindow = MockWindow()
        router.setOpenWorkspaceWindowAction {
            openWindowCallCount += 1
            router.registerWindow(freshWindow.makeTarget())
        }

        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/reopen.pdf")])

        XCTAssertEqual(openWindowCallCount, 1)
        XCTAssertEqual(freshWindow.openedDocumentIDs, [record.id])
        XCTAssertEqual(closedWindow.openedDocumentIDs, [])
    }

    func testMultipleURLsImportsAllAndOpensLastValidPDF() throws {
        let context = try makeInMemoryModelContext()
        let recordA = makeRecord(title: "A")
        let recordB = makeRecord(title: "B")
        var importedNames: [String] = []

        let router = ExternalDocumentRouter(
            importDocument: { url, _ in
                importedNames.append(url.lastPathComponent)
                return url.lastPathComponent == "a.pdf" ? recordA : recordB
            },
            activateApp: {},
            scheduleDeferredCheck: { $0() }
        )
        router.configure { context }
        router.markDidFinishLaunching()

        let window = MockWindow()
        router.registerWindow(window.makeTarget())

        router.handleExternalURLs([
            URL(fileURLWithPath: "/tmp/a.pdf"),
            URL(fileURLWithPath: "/tmp/b.pdf")
        ])

        XCTAssertEqual(importedNames, ["a.pdf", "b.pdf"])
        XCTAssertEqual(window.openedDocumentIDs, [recordB.id])
    }

    func testNonPDFAndImportErrorsSurfaceErrorBannerInReusedWindow() throws {
        let context = try makeInMemoryModelContext()

        let router = ExternalDocumentRouter(
            importDocument: { _, _ in
                throw MockExternalImportError(errorDescription: "Corrupted PDF stream")
            },
            activateApp: {},
            scheduleDeferredCheck: { $0() }
        )
        router.configure { context }
        router.markDidFinishLaunching()

        let window = MockWindow()
        router.registerWindow(window.makeTarget())

        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/notes.txt")])
        XCTAssertEqual(window.shownErrors.count, 1)
        XCTAssertTrue(window.shownErrors[0].contains("notes.txt"))

        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/broken.pdf")])
        XCTAssertEqual(window.shownErrors.count, 2)
        XCTAssertEqual(window.shownErrors[1], "Corrupted PDF stream")
    }

    func testBuffersExternalURLsReceivedBeforeModelContextIsConfigured() throws {
        let context = try makeInMemoryModelContext()
        let record = makeRecord(title: "Early URL Paper")

        let router = ExternalDocumentRouter(
            importDocument: { _, _ in record },
            activateApp: {},
            scheduleDeferredCheck: { $0() }
        )

        let window = MockWindow()
        router.registerWindow(window.makeTarget())

        // URL arrives before configure(modelContextProvider:)
        router.handleExternalURLs([URL(fileURLWithPath: "/tmp/early.pdf")])
        XCTAssertEqual(window.openedDocumentIDs, [])

        router.configure { context }
        XCTAssertEqual(window.openedDocumentIDs, [record.id])
    }
}
