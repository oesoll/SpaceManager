import AppKit
import SwiftUI

enum WindowSurfacePolicy {
    static func configure(_ window: NSWindow) {
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
    }
}

enum WindowIdentity {
    private static let prefix = "SpaceManager.window."

    static func identifier(for stateID: UUID) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier(prefix + stateID.uuidString.lowercased())
    }

    static func frameAutosaveName(for stateID: UUID) -> NSWindow.FrameAutosaveName {
        NSWindow.FrameAutosaveName(prefix + stateID.uuidString.lowercased())
    }
}

/// 저장 화면이 사라졌거나 해상도가 바뀌어도 창 전체를 현재 화면 안으로 옮긴다.
enum WindowFrameRestoration {
    static func fittedFrame(
        _ saved: CGRect,
        visibleFrames: [CGRect],
        fallbackVisibleFrame: CGRect?,
        minimumSize: CGSize
    ) -> CGRect {
        guard !visibleFrames.isEmpty || fallbackVisibleFrame != nil else { return saved }
        let fallback = fallbackVisibleFrame ?? visibleFrames[0]
        let target = visibleFrames.max { lhs, rhs in
            intersectionArea(saved, lhs) < intersectionArea(saved, rhs)
        }.flatMap { intersectionArea(saved, $0) > 0 ? $0 : nil } ?? fallback

        let width = min(max(saved.width, minimumSize.width), target.width)
        let height = min(max(saved.height, minimumSize.height), target.height)
        let x = min(max(saved.minX, target.minX), target.maxX - width)
        let y = min(max(saved.minY, target.minY), target.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }
}

/// 창별 AppState를 실제 NSWindow에 연결하는 보이지 않는 브리지.
struct WindowBindingView: NSViewRepresentable {
    let appState: AppState
    let scanner: RecentActivityScanner
    let title: String

    func makeNSView(context: Context) -> WindowBindingNSView {
        WindowBindingNSView(appState: appState, scanner: scanner, title: title)
    }

    func updateNSView(_ view: WindowBindingNSView, context: Context) {
        view.update(appState: appState, scanner: scanner, title: title)
    }

    static func dismantleNSView(_ view: WindowBindingNSView, coordinator: ()) {
        view.detach()
    }
}

final class WindowBindingNSView: NSView {
    private weak var appState: AppState?
    private weak var boundWindow: NSWindow?
    private var scanner: RecentActivityScanner
    private var title: String
    private var windowObservers: [NSObjectProtocol] = []
    private var pendingPresentationSave: DispatchWorkItem?

    init(appState: AppState, scanner: RecentActivityScanner, title: String) {
        self.appState = appState
        self.scanner = scanner
        self.title = title
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    func update(appState: AppState, scanner: RecentActivityScanner, title: String) {
        self.appState = appState
        self.scanner = scanner
        self.title = title
        bindIfPossible()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        bindIfPossible()
    }

    func detach() {
        flushWindowPresentation()
        removeWindowObservers()
        if let boundWindow, let appState {
            WorkspaceWindowRegistry.shared.detach(window: boundWindow, from: appState)
        }
        boundWindow = nil
    }

    private func bindIfPossible() {
        guard let window, let appState else { return }
        if let boundWindow, boundWindow !== window {
            detach()
        }
        let isNewBinding = boundWindow !== window
        boundWindow = window

        if isNewBinding {
            WindowSurfacePolicy.configure(window)

            let identifier = WindowIdentity.identifier(for: appState.windowStateId)
            window.identifier = identifier
            window.setFrameAutosaveName(WindowIdentity.frameAutosaveName(for: appState.windowStateId))
            restoreWindowPresentation(window: window, appState: appState)
            installWindowObservers(for: window)
        }
        window.title = title

        WorkspaceWindowRegistry.shared.attach(window: window, to: appState)
    }

    private func restoreWindowPresentation(window: NSWindow, appState: AppState) {
        if let saved = appState.restoredWindowFrame {
            let requested = CGRect(
                x: saved.x,
                y: saved.y,
                width: saved.width,
                height: saved.height
            )
            let minimumSize = CGSize(width: 900, height: 600)
            let fitted = WindowFrameRestoration.fittedFrame(
                requested,
                visibleFrames: NSScreen.screens.map(\.visibleFrame),
                fallbackVisibleFrame: NSScreen.main?.visibleFrame,
                minimumSize: minimumSize
            )
            if !window.styleMask.contains(.fullScreen) {
                window.setFrame(fitted, display: false)
            }
        }

        let wantsFullscreen = appState.restoredWindowIsFullscreen
        let wantsZoom = appState.restoredWindowIsZoomed && !wantsFullscreen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak window] in
            guard let self, let window, self.boundWindow === window else { return }
            let isFullscreen = window.styleMask.contains(.fullScreen)
            if wantsFullscreen != isFullscreen {
                window.toggleFullScreen(nil)
            } else if !wantsFullscreen && wantsZoom != window.isZoomed {
                window.zoom(nil)
            }
        }
    }

    private func installWindowObservers(for window: NSWindow) {
        removeWindowObservers()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.scheduleWindowPresentationSave()
            }
        }
    }

    private func removeWindowObservers() {
        pendingPresentationSave?.cancel()
        pendingPresentationSave = nil
        let center = NotificationCenter.default
        windowObservers.forEach(center.removeObserver)
        windowObservers.removeAll()
    }

    private func scheduleWindowPresentationSave() {
        pendingPresentationSave?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.flushWindowPresentation()
        }
        pendingPresentationSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    private func flushWindowPresentation() {
        pendingPresentationSave?.cancel()
        pendingPresentationSave = nil
        guard let window = boundWindow, let appState else { return }
        let isFullscreen = window.styleMask.contains(.fullScreen)
        let isZoomed = !isFullscreen && window.isZoomed
        let frame: WindowFrameState? = (isFullscreen || isZoomed) ? nil : WindowFrameState(
            x: window.frame.origin.x,
            y: window.frame.origin.y,
            width: window.frame.size.width,
            height: window.frame.size.height
        )
        appState.updateWindowPresentation(
            frame: frame,
            isZoomed: isZoomed,
            isFullscreen: isFullscreen
        )
    }
}
