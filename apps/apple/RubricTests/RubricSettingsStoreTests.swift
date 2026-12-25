import Foundation
import XCTest
@testable import Rubric

final class RubricSettingsStoreTests: XCTestCase {
    private var suiteName: String = ""
    private var isolatedDefaults: UserDefaults?

    override func setUp() {
        super.setUp()
        suiteName = "dev.rubric.tests.settings.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        if !suiteName.isEmpty {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
        isolatedDefaults = nil
        super.tearDown()
    }

    @MainActor
    func testIsolatedSettingsStoreDefaultsPersistenceAndConfigNormalization() throws {
        let defaults = try XCTUnwrap(isolatedDefaults)
        let store = RubricSettingsStore(userDefaults: defaults)

        XCTAssertEqual(store.agyBinaryPath, "/opt/homebrew/bin/agy")
        XCTAssertEqual(store.targetLanguageIdentifier, "zh-Hans")
        XCTAssertEqual(store.paperTheme, .original)
        XCTAssertEqual(store.displayLayout, .singlePageContinuous)
        XCTAssertEqual(store.preferredMarkupKind, .highlight)
        XCTAssertEqual(store.preferredMarkupColor, .yellow)

        store.agyBinaryPath = "   "
        store.agyModel = "  gemini-2.5-pro  "
        store.agyEffort = ""
        store.useNoServer = true
        store.paperTheme = .sepia
        store.displayLayout = .twoUpContinuous
        store.displaysAsBook = true
        store.preferredMarkupKind = .underline
        store.preferredMarkupColor = .blue

        let config = store.makeLocalAgyConfig()
        XCTAssertEqual(config.binaryPath, "/opt/homebrew/bin/agy")
        XCTAssertEqual(config.model, "gemini-2.5-pro")
        XCTAssertNil(config.effort)
        XCTAssertTrue(config.useNoServer)

        // Fresh instance backed by the same suite restores persisted values without touching UserDefaults.standard
        let reloaded = RubricSettingsStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.paperTheme, .sepia)
        XCTAssertEqual(reloaded.displayLayout, .twoUpContinuous)
        XCTAssertTrue(reloaded.displaysAsBook)
        XCTAssertEqual(reloaded.preferredMarkupKind, .underline)
        XCTAssertEqual(reloaded.preferredMarkupColor, .blue)
    }

    @MainActor
    func testReaderWindowCoordinatorUsesInjectedSettingsAndEscapePriorityChain() throws {
        let defaults = try XCTUnwrap(isolatedDefaults)
        let settings = RubricSettingsStore(userDefaults: defaults)
        settings.paperTheme = .dark
        settings.displayLayout = .singlePage
        settings.displaysAsBook = true
        settings.preferredMarkupKind = .strikeOut
        settings.preferredMarkupColor = .pink

        let coordinator = ReaderWindowCoordinator(settings: settings)
        coordinator.applyUserSettingsDefaults()

        XCTAssertEqual(coordinator.navigator.paperTheme, .dark)
        XCTAssertEqual(coordinator.navigator.displayLayout, .singlePage)
        XCTAssertTrue(coordinator.navigator.displaysAsBook)
        XCTAssertEqual(coordinator.navigator.markupTool.kind, .strikeOut)
        XCTAssertEqual(coordinator.navigator.markupTool.color, .pink)

        coordinator.applyPaperTheme(.sepia)
        XCTAssertEqual(settings.paperTheme, .sepia)

        // Verify Escape key priority: search > continuous markup > none
        coordinator.searchController.present()
        coordinator.navigator.selectMarkupTool(kind: .highlight, color: .green, enableContinuous: true)

        XCTAssertTrue(coordinator.dismissHighestPriorityOverlay())
        XCTAssertFalse(coordinator.searchController.isPresented)
        XCTAssertTrue(coordinator.navigator.markupTool.continuousEnabled)

        XCTAssertTrue(coordinator.dismissHighestPriorityOverlay())
        XCTAssertFalse(coordinator.navigator.markupTool.continuousEnabled)

        XCTAssertFalse(coordinator.dismissHighestPriorityOverlay())
    }
}
