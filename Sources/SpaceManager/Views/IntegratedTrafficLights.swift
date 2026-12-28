import AppKit
import SwiftUI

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
    private weak var originalSuperview: NSView?
    private var originalFrames: [NSWindow.ButtonType: CGRect] = [:]
    private var fullScreenButtons: [NSButton] = []
    private var minimizeAfterFullScreen = false
    private let buttonTypes: [NSWindow.ButtonType] = [
        .closeButton,
        .miniaturizeButton,
        .zoomButton,
    ]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(windowModeChanged), name: name, object: window)
            }
        }
        attachButtonsIfNeeded()
    }

    @objc private func windowModeChanged() {
        attachButtonsIfNeeded()
        if minimizeAfterFullScreen, let window, !window.styleMask.contains(.fullScreen) {
            minimizeAfterFullScreen = false
            window.miniaturize(nil)
        }
    }

    func attachButtonsIfNeeded() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            if fullScreenButtons.isEmpty {
                for type in buttonTypes {
                    guard let button = NSWindow.standardWindowButton(type, for: [.titled, .closable, .miniaturizable, .resizable]) else { continue }
                    if let previous = window.standardWindowButton(type), previous.superview === self {
                        previous.isHidden = true
                    }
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
            needsLayout = true
            return
        }
        fullScreenButtons.forEach { $0.removeFromSuperview() }
        fullScreenButtons.removeAll()
        let buttons = buttonTypes.compactMap { type in
            window.standardWindowButton(type).map { (type, $0) }
        }
        guard !buttons.isEmpty else { return }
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
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let window else { return }
        let buttons = fullScreenButtons.isEmpty ? buttonTypes.compactMap { window.standardWindowButton($0) } : fullScreenButtons
        var x: CGFloat = 0
        for button in buttons {
            let size = button.frame.size
            button.frame = CGRect(
                x: x,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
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
        guard let originalSuperview, let window else { return }
        for type in buttonTypes {
            guard let button = window.standardWindowButton(type),
                  button.superview === self else { continue }
            button.removeFromSuperview()
            originalSuperview.addSubview(button)
            if let frame = originalFrames[type] { button.frame = frame }
        }
    }

}
