import AppKit
import SwiftUI

struct WindowLifecycleObserver: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void
    var onWindowUpdated: (NSWindow) -> Void = { _ in }
    let onWillCloseOrTerminate: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onWindowAttached: onWindowAttached,
            onWindowUpdated: onWindowUpdated,
            onWillCloseOrTerminate: onWillCloseOrTerminate
        )
    }

    func makeNSView(context: Context) -> ObserverNSView {
        let view = ObserverNSView()
        let coordinator = context.coordinator
        view.onWindowChange = { [weak coordinator] window in
            coordinator?.attach(to: window)
            if let window {
                coordinator?.onWindowUpdated(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: ObserverNSView, context: Context) {
        context.coordinator.onWindowAttached = onWindowAttached
        context.coordinator.onWindowUpdated = onWindowUpdated
        context.coordinator.onWillCloseOrTerminate = onWillCloseOrTerminate
        if let window = nsView.window {
            context.coordinator.attach(to: window)
            context.coordinator.onWindowUpdated(window)
        }
    }

    static func dismantleNSView(_ nsView: ObserverNSView, coordinator: Coordinator) {
        nsView.onWindowChange = nil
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
        var onWindowUpdated: (NSWindow) -> Void
        var onWillCloseOrTerminate: () -> Void
        private weak var observedWindow: NSWindow?
        private let tokenBag = ObserverTokenBag()

        init(
            onWindowAttached: @escaping (NSWindow) -> Void,
            onWindowUpdated: @escaping (NSWindow) -> Void,
            onWillCloseOrTerminate: @escaping () -> Void
        ) {
            self.onWindowAttached = onWindowAttached
            self.onWindowUpdated = onWindowUpdated
            self.onWillCloseOrTerminate = onWillCloseOrTerminate
        }

        func attach(to window: NSWindow?) {
            guard window !== observedWindow else { return }
            tokenBag.removeAll()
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
            tokenBag.replace(with: [closeToken, terminateToken])
        }

        func detach() {
            tokenBag.removeAll()
            observedWindow = nil
        }
    }
}
