import Foundation

/// Thread-safe holder for `NotificationCenter` observer tokens (and an optional
/// cancellable debounce task) that guarantees observer removal on `deinit`.
final class ObserverTokenBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []
    private var debounceTask: Task<Void, Never>?

    func replace(with newTokens: [NSObjectProtocol]) {
        let old = lock.withLock { () -> [NSObjectProtocol] in
            let previous = tokens
            tokens = newTokens
            return previous
        }
        for token in old {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func removeAll() {
        replace(with: [])
    }

    func replaceDebounceTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { () -> Task<Void, Never>? in
            let previous = debounceTask
            debounceTask = task
            return previous
        }
        old?.cancel()
    }

    deinit {
        let (currentTokens, currentTask) = lock.withLock { () -> ([NSObjectProtocol], Task<Void, Never>?) in
            let t = tokens
            let d = debounceTask
            tokens = []
            debounceTask = nil
            return (t, d)
        }
        currentTask?.cancel()
        for token in currentTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
