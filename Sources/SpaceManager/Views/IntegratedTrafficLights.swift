import AppKit
import SwiftUI

/// JungGyul의 SpaceManager #1에서 가져온 창 버튼 배치와 전체 화면 전환 처리.
struct IntegratedTrafficLights: NSViewRepresentable {
    func makeNSView(context: Context) -> IntegratedTrafficLightNSView {
        IntegratedTrafficLightNSView()
    }

    func updateNSView(_ view: IntegratedTrafficLightNSView, context: Context) {
        view.attachButtonsIfNeeded()
    }

    static func dismantleNSView(_ view: IntegratedTrafficLightNSView, coordinator: ()) {
        view.restoreButtons()
    }
}

final class IntegratedTrafficLightNSView: NSView {
    // AppKit may put the buttons back in the titlebar after ordering a window.
    // Track the destination independently of the buttons' current superview.
    private static let hosts = NSMapTable<NSWindow, IntegratedTrafficLightNSView>.weakToWeakObjects()

    static func host(in window: NSWindow) -> IntegratedTrafficLightNSView? {
        hosts.object(forKey: window)
    }

    private weak var originalSuperview: NSView?
    private var originalFrames: [NSWindow.ButtonType: CGRect] = [:]
    private var fullScreenButtons: [NSButton] = []
    private var minimizeAfterFullScreen = false
    private var frameObservers: [NSObjectProtocol] = []
    private var watchedButtons: [ObjectIdentifier] = []
    private let buttonTypes: [NSWindow.ButtonType] = [
        .closeButton,
        .miniaturizeButton,
        .zoomButton,
    ]

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // SwiftUI가 뷰를 분리한 뒤에는 window가 nil이라 원래 버튼을 돌려보낼 수 없다.
        if let window, window !== newWindow { restoreButtons() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            Self.hosts.setObject(self, forKey: window)
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowModeChanged), name: name, object: window)
            }
        }
        attachButtonsIfNeeded()
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard let window, Self.host(in: window) === self, fullScreenButtons.isEmpty else { return }
        // Wait until the system has finished reparenting the original button.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, Self.host(in: window) === self else { return }
            self.attachButtonsIfNeeded()
        }
    }

    @objc private func windowModeChanged() {
        attachButtonsIfNeeded()
        if minimizeAfterFullScreen, let window, !window.styleMask.contains(.fullScreen) {
            minimizeAfterFullScreen = false
            window.miniaturize(nil)
        }
    }

    func attachButtonsIfNeeded() {
        guard let window, Self.host(in: window) === self else { return }
        if window.styleMask.contains(.fullScreen) {
            if fullScreenButtons.isEmpty {
                for type in buttonTypes {
                    guard let button = NSWindow.standardWindowButton(type, for: [.titled, .closable, .miniaturizable, .resizable]) else { continue }
                    window.standardWindowButton(type)?.isHidden = true
                    button.target = self
                    switch type {
                    case .closeButton: button.action = #selector(closeWindow)
                    case .miniaturizeButton: button.action = #selector(minimizeWindow)
                    default: button.action = #selector(leaveFullScreen)
                    }
                    addSubview(button)
                    fullScreenButtons.append(button)
                }
            }
            watchButtonFrames()
            needsLayout = true
            return
        }
        fullScreenButtons.forEach { $0.removeFromSuperview() }
        fullScreenButtons.removeAll()
        let buttons = buttonTypes.compactMap { type in
            window.standardWindowButton(type).map { (type, $0) }
        }
        guard !buttons.isEmpty else { return }
        if buttons.allSatisfy({ $0.1.superview === self && !$0.1.isHidden }) { return }
        if originalSuperview == nil {
            originalSuperview = buttons[0].1.superview
            for (type, button) in buttons { originalFrames[type] = button.frame }
        }
        for (_, button) in buttons {
            if button.superview !== self {
                button.removeFromSuperview()
                addSubview(button)
            }
            button.isHidden = false
        }
        watchButtonFrames()
        needsLayout = true
    }

    private var hostedButtons: [NSButton] {
        guard let window else { return [] }
        return fullScreenButtons.isEmpty ? buttonTypes.compactMap { window.standardWindowButton($0) } : fullScreenButtons
    }

    /// AppKit은 창 크기가 바뀔 때 등에 신호등을 타이틀바 기본 자리(9, 9)로 되돌린다 — 버튼이 이 뷰 안에 있어도.
    /// 이 뷰는 크기가 그대로라 layout()이 다시 돌지 않으니, 버튼이 옮겨질 때마다 제자리로 놓는다. 알림을 보내는
    /// 버튼 자신은 그 알림 안에서 옮기면 AppKit이 받지 않아서(12/29 시험), 다른 버튼은 바로 놓고 레이아웃을
    /// 한 번 더 청한다 — 창 크기를 바꾸는 그 레이아웃 단계에서 그리기 전에 놓인다.
    private func watchButtonFrames() {
        let buttons = hostedButtons
        let ids = buttons.map(ObjectIdentifier.init)
        guard ids != watchedButtons else { return }
        stopWatchingButtonFrames()
        watchedButtons = ids
        frameObservers = buttons.map { button in
            button.postsFrameChangedNotifications = true
            return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: button,
                                                          queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.placeButtons()
                    self?.needsLayout = true
                }
            }
        }
    }

    private func stopWatchingButtonFrames() {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
        frameObservers.removeAll()
        watchedButtons.removeAll()
    }

    override func layout() {
        super.layout()
        placeButtons()
    }

    /// 세로 가운데, 6pt 간격. 이미 제자리면 건드리지 않는다(프레임 알림이 되풀이되지 않게).
    private func placeButtons() {
        var x: CGFloat = 0
        for button in hostedButtons where button.superview === self {
            let size = button.frame.size
            let frame = CGRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            if button.frame != frame { button.frame = frame }
            x += size.width + 6
        }
    }

    @objc private func closeWindow() { window?.performClose(nil) }
    @objc private func leaveFullScreen() { window?.toggleFullScreen(nil) }
    @objc private func minimizeWindow() {
        minimizeAfterFullScreen = true
        window?.toggleFullScreen(nil)
    }

    func restoreButtons() {
        if let window, Self.host(in: window) === self { Self.hosts.removeObject(forKey: window) }
        NotificationCenter.default.removeObserver(self)
        stopWatchingButtonFrames()
        fullScreenButtons.forEach { $0.removeFromSuperview() }
        fullScreenButtons.removeAll()
        minimizeAfterFullScreen = false
        defer {
            originalSuperview = nil
            originalFrames.removeAll()
        }
        guard let originalSuperview, let window else { return }
        for type in buttonTypes {
            guard let button = window.standardWindowButton(type),
                  button.superview === self else { continue }
            button.isHidden = true
            button.removeFromSuperview()
            originalSuperview.addSubview(button)
            if let frame = originalFrames[type] { button.frame = frame }
        }
    }

    deinit {
        frameObservers.forEach(NotificationCenter.default.removeObserver)
    }
}
