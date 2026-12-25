import Foundation

struct ReadingLocation: Equatable, Sendable {
    let page: Int
    let rects: [[Double]]?

    init(page: Int, rects: [[Double]]? = nil) {
        self.page = page
        self.rects = rects
    }
}

struct ReadingHistoryStack: Equatable, Sendable {
    private(set) var backStack: [ReadingLocation] = []
    private(set) var forwardStack: [ReadingLocation] = []
    private let maxDepth: Int

    init(maxDepth: Int = 50) {
        self.maxDepth = max(maxDepth, 1)
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    mutating func recordJump(from origin: ReadingLocation, to destination: ReadingLocation) {
        if origin.page == destination.page && origin.rects == destination.rects {
            return
        }
        if backStack.last?.page != origin.page || origin.rects != backStack.last?.rects {
            backStack.append(origin)
            if backStack.count > maxDepth {
                backStack.removeFirst(backStack.count - maxDepth)
            }
        }
        forwardStack.removeAll()
    }

    mutating func goBack(current: ReadingLocation) -> ReadingLocation? {
        guard let target = backStack.popLast() else { return nil }
        forwardStack.append(current)
        if forwardStack.count > maxDepth {
            forwardStack.removeFirst(forwardStack.count - maxDepth)
        }
        return target
    }

    mutating func goForward(current: ReadingLocation) -> ReadingLocation? {
        guard let target = forwardStack.popLast() else { return nil }
        backStack.append(current)
        if backStack.count > maxDepth {
            backStack.removeFirst(backStack.count - maxDepth)
        }
        return target
    }

    mutating func reset() {
        backStack.removeAll()
        forwardStack.removeAll()
    }
}
