import Foundation
import Observation

@Observable
@MainActor
final class ReaderSearchController {
    var isPresented: Bool = false
    var query: String = ""
    var caseSensitive: Bool = false
    var isResultsExpanded: Bool = false
    private(set) var matches: [PDFSearchMatch] = []
    private(set) var activeIndex: Int = 0

    private let performSearch: @MainActor (String, Bool) -> [PDFSearchMatch]
    private let clearResults: @MainActor () -> Void
    private let jumpToMatch: @MainActor (PDFSearchMatch) -> Void
    private let debounceMilliseconds: Int
    private var debounceTask: Task<Void, Never>?

    init(
        debounceMilliseconds: Int = 0,
        performSearch: @escaping @MainActor (String, Bool) -> [PDFSearchMatch],
        clearResults: @escaping @MainActor () -> Void,
        jumpToMatch: @escaping @MainActor (PDFSearchMatch) -> Void
    ) {
        self.debounceMilliseconds = max(0, debounceMilliseconds)
        self.performSearch = performSearch
        self.clearResults = clearResults
        self.jumpToMatch = jumpToMatch
    }

    convenience init(navigator: PDFNavigator) {
        self.init(
            debounceMilliseconds: 150,
            performSearch: { [weak navigator] query, caseSensitive in
                guard let navigator else { return [] }
                navigator.search(query, caseSensitive: caseSensitive)
                return navigator.searchMatches
            },
            clearResults: { [weak navigator] in
                navigator?.clearSearch()
            },
            jumpToMatch: { [weak navigator] match in
                _ = navigator?.jumpTo(
                    page: match.page,
                    rects: match.rects,
                    flash: true,
                    recordHistory: true
                )
            }
        )
    }

    func present() {
        isPresented = true
    }

    func dismiss() {
        debounceTask?.cancel()
        debounceTask = nil
        isPresented = false
        isResultsExpanded = false
        matches = []
        activeIndex = 0
        clearResults()
    }

    func handleQueryChanged() {
        debounceTask?.cancel()
        debounceTask = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clearResults()
            matches = []
            activeIndex = 0
            return
        }

        if debounceMilliseconds == 0 {
            executeCurrentQuery()
            return
        }

        let delay = debounceMilliseconds
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch {
                return
            }
            self?.executeCurrentQuery()
        }
    }

    private func executeCurrentQuery() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let nextMatches = performSearch(query, caseSensitive)
        matches = nextMatches
        activeIndex = 0
        if let first = nextMatches.first {
            jumpToMatch(first)
        }
    }

    func step(delta: Int) {
        guard !matches.isEmpty else { return }
        let count = matches.count
        let wrapped = ((activeIndex + delta) % count + count) % count
        selectMatch(at: wrapped)
    }

    func selectMatch(at index: Int) {
        guard matches.indices.contains(index) else { return }
        activeIndex = index
        jumpToMatch(matches[index])
    }
}
