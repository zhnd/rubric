import SwiftUI

struct ReaderCommandActions: Sendable {
    let returnToLibrary: @MainActor () -> Void
    let toggleSearch: @MainActor () -> Void
    let findNext: @MainActor () -> Void
    let findPrevious: @MainActor () -> Void
    let zoomIn: @MainActor () -> Void
    let zoomOut: @MainActor () -> Void
    let actualSize: @MainActor () -> Void
    let zoomToFit: @MainActor () -> Void
    let setDisplayLayout: @MainActor (PDFDisplayLayout) -> Void
    let toggleDisplaysAsBook: @MainActor () -> Void
    let openGoToPage: @MainActor () -> Void
    let goBackHistory: @MainActor () -> Void
    let goForwardHistory: @MainActor () -> Void
    let toggleBookmark: @MainActor () -> Void
    let applyHighlight: @MainActor () -> Void
    let applyUnderline: @MainActor () -> Void
    let applyStrikeOut: @MainActor () -> Void
    let saveAnnotations: @MainActor () -> Void
    let exportMarkdownNotes: @MainActor () -> Void
    let exportAnnotatedPDF: @MainActor () -> Void
    let toggleSidebar: @MainActor () -> Void
    let toggleInspector: @MainActor () -> Void
    let translateSelection: @MainActor () -> Void
}

private struct ReaderCommandsFocusedKey: FocusedValueKey {
    typealias Value = ReaderCommandActions
}

extension FocusedValues {
    var readerCommands: ReaderCommandActions? {
        get { self[ReaderCommandsFocusedKey.self] }
        set { self[ReaderCommandsFocusedKey.self] = newValue }
    }
}
