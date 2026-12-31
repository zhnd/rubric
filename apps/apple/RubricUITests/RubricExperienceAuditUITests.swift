import AppKit
import CoreGraphics
import CoreText
import PDFKit
import XCTest

@MainActor
final class RubricExperienceAuditUITests: XCTestCase {
    private var tempDir: URL?

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    override func tearDownWithError() throws {
        if let dir = tempDir, FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
    }

    func testInteractiveExperienceAuditAndScreenshots() throws {
        let pdfURL = try createSyntheticAcademicPaperPDF()

        let app = XCUIApplication()
        app.launchArguments = [
            "--uitest-in-memory",
            "--uitest-pdf-path", pdfURL.path
        ]
        app.launch()
        app.activate()

        // Wait for Reader window to appear (Library opens first, then auto-opens Reader window).
        let readerWindow = app.windows.matching(NSPredicate(format: "title CONTAINS[c] %@", "Agentic Bug Reproduction")).firstMatch
        let fallbackWindow = app.windows.element(boundBy: 0)
        let activeWindow = readerWindow.waitForExistence(timeout: 8) ? readerWindow : fallbackWindow
        XCTAssertTrue(activeWindow.waitForExistence(timeout: 5), "Reader window failed to appear")
        Thread.sleep(forTimeInterval: 1.0)

        // 01. Initial Reader state (Default Light / Original paper / Outline sidebar)
        attachScreenshot(activeWindow, name: "01-initial-reader")
        attachText(activeWindow.debugDescription, name: "01-initial-reader-tree")

        // 02. Drag-select text in the right column of page 1 to reveal SelectionFloatingBar
        let startDrag = activeWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.36))
        let endDrag = activeWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.42))
        startDrag.press(forDuration: 0.08, thenDragTo: endDrag)
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot(activeWindow, name: "02-selection-floating-bar")

        // 03. Trigger Highlight via shortcut Ctrl+Cmd+H
        activeWindow.typeKey("h", modifierFlags: [.control, .command])
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot(activeWindow, name: "03-after-highlight")

        // 04. Right-click on the highlighted text to inspect Preview-style annotation context menu
        let highlightMid = activeWindow.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.39))
        highlightMid.rightClick()
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot(activeWindow, name: "04-highlight-context-menu")
        attachText(activeWindow.debugDescription, name: "04-highlight-context-menu-tree")
        activeWindow.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.3)

        // 05. Switch sidebar to "批注" tab
        let annotationsTab = activeWindow.radioButtons["批注"].firstMatch
        if annotationsTab.exists {
            annotationsTab.click()
            Thread.sleep(forTimeInterval: 0.5)
        }
        attachScreenshot(activeWindow, name: "05-sidebar-annotations")

        // 06. Add bookmark (Cmd+D) and switch sidebar to "书签" tab
        activeWindow.typeKey("d", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.4)
        let bookmarksTab = activeWindow.radioButtons["书签"].firstMatch
        if bookmarksTab.exists {
            bookmarksTab.click()
            Thread.sleep(forTimeInterval: 0.5)
        }
        attachScreenshot(activeWindow, name: "06-sidebar-bookmarks")

        // 07. Switch sidebar to "缩略图" tab
        let thumbsTab = activeWindow.radioButtons["缩略图"].firstMatch
        if thumbsTab.exists {
            thumbsTab.click()
            Thread.sleep(forTimeInterval: 0.6)
        }
        attachScreenshot(activeWindow, name: "07-sidebar-thumbnails")

        // 08. Press Cmd+F to test search bar focus & Escape dismissal
        activeWindow.typeKey("f", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.4)
        let searchField = activeWindow.textFields["在文档中搜索…"].firstMatch
        let hasFocusBeforeClick = (searchField.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
        // Paste ASCII query so Chinese/Japanese macOS IME candidate popups cannot hijack typeText().
        let pasteboard = NSPasteboard.general
        let previousClipboard = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString("transformer", forType: .string)
        activeWindow.typeKey("v", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 0.5)
        pasteboard.clearContents()
        if let previousClipboard {
            pasteboard.setString(previousClipboard, forType: .string)
        }
        let searchValueAfterType = (searchField.value as? String) ?? ""
        attachScreenshot(activeWindow, name: "08-search-bar-cmd-f")
        activeWindow.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.3)
        let searchStillOpenAfterEsc = searchField.exists
        attachText(
            """
            Cmd+F searchField.exists=\(searchField.exists)
            hasKeyboardFocusBeforeClick=\(hasFocusBeforeClick)
            valueAfterTyping='\(searchValueAfterType)'
            stillOpenAfterEsc=\(searchStillOpenAfterEsc)
            """,
            name: "08-search-audit"
        )

        // 09. Open Go To Page sheet via Opt+Cmd+G
        activeWindow.typeKey("g", modifierFlags: [.option, .command])
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot(activeWindow, name: "09-go-to-page-sheet")
        activeWindow.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.3)

        // 10. Open Display & Paper menu and switch to Sepia then Dark
        let displayMenu = activeWindow.toolbars.menuButtons["显示与纸色"].firstMatch
        if displayMenu.exists {
            displayMenu.click()
            Thread.sleep(forTimeInterval: 0.4)
            attachScreenshot(activeWindow, name: "10a-display-menu-open")
            let sepiaItem = app.menuItems["暖纸"].firstMatch
            if sepiaItem.exists {
                sepiaItem.click()
                Thread.sleep(forTimeInterval: 0.6)
                attachScreenshot(activeWindow, name: "10b-paper-sepia")
            }
            displayMenu.click()
            Thread.sleep(forTimeInterval: 0.4)
            let darkItem = app.menuItems["暗色"].firstMatch
            if darkItem.exists {
                darkItem.click()
                Thread.sleep(forTimeInterval: 0.6)
                attachScreenshot(activeWindow, name: "10c-paper-dark")
            }
            displayMenu.click()
            Thread.sleep(forTimeInterval: 0.4)
            let origItem = app.menuItems["原色"].firstMatch
            if origItem.exists {
                origItem.click()
                Thread.sleep(forTimeInterval: 0.5)
            }
        }

        // 11. Toggle Agent Inspector via Opt+Cmd+I
        activeWindow.typeKey("i", modifierFlags: [.option, .command])
        Thread.sleep(forTimeInterval: 0.8)
        attachScreenshot(activeWindow, name: "11-three-pane-inspector")

        // 12. Toggle Continuous Markup Mode via Ctrl+Cmd+H (no selection) to inspect toolbar state
        activeWindow.typeKey("h", modifierFlags: [.control, .command])
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot(activeWindow, name: "12-continuous-markup-active")

        app.terminate()
    }

    func testTopBarLayoutAcrossLibraryAndReaderTransitions() throws {
        let pdfURL = try createSyntheticAcademicPaperPDF()

        let app = XCUIApplication()
        app.launchArguments = [
            "--uitest-in-memory",
            "--uitest-pdf-path", pdfURL.path
        ]
        app.launch()
        app.activate()

        let mainWindow = app.windows.element(boundBy: 0)
        XCTAssertTrue(mainWindow.waitForExistence(timeout: 8), "Main window failed to appear")
        let readerTitlePredicate = NSPredicate(format: "title CONTAINS[c] %@", "Agentic Bug Reproduction")
        expectation(for: readerTitlePredicate, evaluatedWith: mainWindow)
        waitForExpectations(timeout: 8)
        Thread.sleep(forTimeInterval: 0.6)

        attachScreenshot(mainWindow, name: "topbar-01-reader-initial")
        attachText(mainWindow.debugDescription, name: "topbar-01-reader-tree")
        assertReaderTopBarGeometry(in: mainWindow, label: "initial open")

        // Hide sidebar via Ctrl+Cmd+S
        mainWindow.typeKey("s", modifierFlags: [.control, .command])
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot(mainWindow, name: "topbar-02-reader-sidebar-hidden")

        // Restore sidebar via Ctrl+Cmd+S
        mainWindow.typeKey("s", modifierFlags: [.control, .command])
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot(mainWindow, name: "topbar-03-reader-sidebar-restored")
        assertReaderTopBarGeometry(in: mainWindow, label: "sidebar restored")

        // Open Agent Inspector via Opt+Cmd+I
        mainWindow.typeKey("i", modifierFlags: [.option, .command])
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot(mainWindow, name: "topbar-04-reader-with-inspector")

        // Return to Library via Cmd+L
        mainWindow.typeKey("l", modifierFlags: .command)
        let libraryTitlePredicate = NSPredicate(format: "title CONTAINS[c] %@", "全部文档")
        expectation(for: libraryTitlePredicate, evaluatedWith: mainWindow)
        waitForExpectations(timeout: 5)
        Thread.sleep(forTimeInterval: 0.5)
        attachScreenshot(mainWindow, name: "topbar-05-returned-to-library")
        attachText(mainWindow.debugDescription, name: "topbar-05-library-tree")

        XCTAssertFalse(mainWindow.toolbars.buttons["返回文库"].exists, "Back button should not leak into Library toolbar")
        XCTAssertFalse(mainWindow.toolbars.buttons["Agent 助手"].exists, "Inspector toggle should not leak into Library toolbar")
        XCTAssertTrue(mainWindow.toolbars.buttons["导入 PDF"].exists, "Library import button should be present")

        // Re-open document from Library to verify repeated round-trips preserve toolbar geometry
        let docTitle = mainWindow.staticTexts.matching(NSPredicate(format: "value CONTAINS[c] %@", "Agentic Bug Reproduction")).firstMatch
        XCTAssertTrue(docTitle.waitForExistence(timeout: 3), "Document card should appear in Library")
        docTitle.click()
        expectation(for: readerTitlePredicate, evaluatedWith: mainWindow)
        waitForExpectations(timeout: 5)
        Thread.sleep(forTimeInterval: 0.6)
        attachScreenshot(mainWindow, name: "topbar-06-reader-reopened")
        assertReaderTopBarGeometry(in: mainWindow, label: "reopened from library")

        app.terminate()
    }

    private func assertReaderTopBarGeometry(in window: XCUIElement, label: String) {
        let toolbar = window.toolbars.firstMatch
        XCTAssertTrue(toolbar.exists, "[\(label)] Toolbar should exist")

        let sidebarMenu = toolbar.menuButtons["sidebar.left"].firstMatch
        let backButton = toolbar.buttons["返回文库"].firstMatch
        XCTAssertTrue(sidebarMenu.exists, "[\(label)] Sidebar menu button should exist")
        XCTAssertTrue(backButton.exists, "[\(label)] Return to Library button should exist")

        // Sidebar menu stays to the left of the Back button (inside sidebar section)
        XCTAssertLessThanOrEqual(
            sidebarMenu.frame.maxX,
            backButton.frame.minX + 2,
            "[\(label)] Sidebar menu (\(sidebarMenu.frame)) must stay left of Back button (\(backButton.frame))"
        )

        // First sidebar scroll view starts at or below toolbar bottom (never under traffic lights)
        let splitView = window.splitGroups.matching(NSPredicate(format: "identifier CONTAINS %@", "SidebarNavigationSplitView")).firstMatch
        if splitView.exists {
            let sidebarScroll = splitView.scrollViews.element(boundBy: 0)
            if sidebarScroll.exists {
                XCTAssertGreaterThanOrEqual(
                    sidebarScroll.frame.minY,
                    toolbar.frame.maxY - 2,
                    "[\(label)] Sidebar scroll view (\(sidebarScroll.frame)) must not overlap toolbar (\(toolbar.frame))"
                )
            }
        }
    }

    // MARK: - Helpers

    private func attachScreenshot(_ element: XCUIElement, name: String) {
        let attachment = XCTAttachment(screenshot: element.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachText(_ text: String, name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func createSyntheticAcademicPaperPDF() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rubric-uitest-doc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir

        let fileURL = dir.appendingPathComponent("Agentic-Bug-Reproduction.pdf")
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "RubricUITests", code: 1)
        }

        // Page 1: Title + Two-column academic layout
        ctx.beginPDFPage(nil)
        drawText(
            "Agentic Bug Reproduction for Effective Automated Program Repair",
            fontSize: 18,
            bold: true,
            in: CGRect(x: 48, y: 690, width: 516, height: 54),
            context: ctx
        )
        drawText(
            "ABSTRACT\nBug reports often lack sufficient detail for developers to reproduce and fix the underlying defects. Neural architectures use trans-former blocks for sequence modeling across code and execution traces. Experimental evaluation confirms substantial accuracy gains over prior baselines.",
            fontSize: 11,
            bold: false,
            in: CGRect(x: 48, y: 420, width: 240, height: 240),
            context: ctx
        )
        drawText(
            "1 INTRODUCTION\nBug reproduction is a critical part of the software debugging process. Automated bug reproduction tests validate candidate patches generated by large language models and reduce manual triage time across industrial codebases.",
            fontSize: 11,
            bold: false,
            in: CGRect(x: 320, y: 420, width: 240, height: 240),
            context: ctx
        )
        ctx.endPDFPage()

        // Page 2
        ctx.beginPDFPage(nil)
        drawText(
            "2 METHODOLOGY & EVALUATION\nOur agentic workflow iteratively explores repository context, synthesizes minimal failing tests, and verifies patch fixes across benchmarks.",
            fontSize: 12,
            bold: false,
            in: CGRect(x: 48, y: 540, width: 516, height: 180),
            context: ctx
        )
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = try XCTUnwrap(PDFDocument(data: data as Data))
        doc.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "Agentic Bug Reproduction for Effective Automated Program Repair",
            PDFDocumentAttribute.authorAttribute: "Runxiang Cheng et al."
        ]
        if let p1 = doc.page(at: 0), let p2 = doc.page(at: 1) {
            let root = PDFOutline()
            let o1 = PDFOutline()
            o1.label = "1. Introduction"
            o1.destination = PDFDestination(page: p1, at: CGPoint(x: 48, y: 660))
            root.insertChild(o1, at: 0)
            let o2 = PDFOutline()
            o2.label = "2. Methodology & Evaluation"
            o2.destination = PDFDestination(page: p2, at: CGPoint(x: 48, y: 700))
            root.insertChild(o2, at: 1)
            doc.outlineRoot = root
        }
        XCTAssertTrue(doc.write(to: fileURL))
        return fileURL
    }

    private func drawText(_ string: String, fontSize: CGFloat, bold: Bool, in rect: CGRect, context: CGContext) {
        let name = (bold ? "Helvetica-Bold" : "Helvetica") as CFString
        let font = CTFontCreateWithName(name, fontSize, nil)
        let attributed = NSAttributedString(string: string, attributes: [.font: font])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attributed.length), path, nil)
        CTFrameDraw(frame, context)
    }
}
