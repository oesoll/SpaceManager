import AppKit
import SwiftUI

/// Handles tap vs. press-and-hold directly in AppKit so single clicks commit
/// immediately on mouse-up without SwiftUI gesture-disambiguation delays.
struct PressHoldInteraction: NSViewRepresentable {
    var isEnabled = true
    var holdDuration: TimeInterval = 0.42
    var graceDelay: TimeInterval = 0.08
    let accessibilityLabel: String
    var toolTip: String? = nil
    var onPressedChanged: (Bool) -> Void = { _ in }
    var onHoldingChanged: (Bool) -> Void = { _ in }
    var onHoverChanged: ((Bool) -> Void)? = nil
    let onTap: () -> Void
    var onHold: (() -> Void)? = nil
    var drag: PaneDragHandlers?

    func makeNSView(context: Context) -> PressHoldMouseView {
        PressHoldMouseView()
    }

    func updateNSView(_ view: PressHoldMouseView, context: Context) {
        view.drag = drag
        view.configure(
            isEnabled: isEnabled,
            holdDuration: holdDuration,
            graceDelay: graceDelay,
            accessibilityLabel: accessibilityLabel,
            toolTip: toolTip,
            onPressedChanged: onPressedChanged,
            onHoldingChanged: onHoldingChanged,
            onHoverChanged: onHoverChanged,
            onTap: onTap,
            onHold: onHold
        )
    }
}

final class PressHoldMouseView: NSView {
    private var isEnabled = true
    private var holdDuration: TimeInterval = 0.42
    private var graceDelay: TimeInterval = 0.08
    private var onPressedChanged: (Bool) -> Void = { _ in }
    private var onHoldingChanged: (Bool) -> Void = { _ in }
    private var onHoverChanged: ((Bool) -> Void)?
    private var onTap: () -> Void = {}
    private var onHold: (() -> Void)?

    var drag: PaneDragHandlers?
    private var activeDrag: PaneDragHandlers?
    private let cancellation = PaneDragCancellation()
    private var tracking = false
    private var didTriggerHold = false
    private var pressOrigin = NSPoint.zero
    private var isPressedState = false
    private var isHoldingState = false
    private var graceWork: DispatchWorkItem?
    private var holdWork: DispatchWorkItem?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        graceWork?.cancel()
        holdWork?.cancel()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var hitBounds: NSRect { bounds.insetBy(dx: -10, dy: -10) }

    func configure(
        isEnabled: Bool,
        holdDuration: TimeInterval,
        graceDelay: TimeInterval,
        accessibilityLabel: String,
        toolTip: String?,
        onPressedChanged: @escaping (Bool) -> Void,
        onHoldingChanged: @escaping (Bool) -> Void,
        onHoverChanged: ((Bool) -> Void)?,
        onTap: @escaping () -> Void,
        onHold: (() -> Void)?
    ) {
        let wasEnabled = self.isEnabled
        self.isEnabled = isEnabled
        self.holdDuration = holdDuration
        self.graceDelay = graceDelay
        self.onPressedChanged = onPressedChanged
        self.onHoldingChanged = onHoldingChanged
        self.onHoverChanged = onHoverChanged
        self.onTap = onTap
        self.onHold = onHold
        if self.toolTip != toolTip { self.toolTip = toolTip }
        if self.accessibilityLabel() != accessibilityLabel { setAccessibilityLabel(accessibilityLabel) }
        if self.isAccessibilityEnabled() != isEnabled { setAccessibilityEnabled(isEnabled) }
        if wasEnabled && !isEnabled {
            resetTracking()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onTap()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // inVisibleRect follows the view through layout and live resizing.
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            resetTracking()
            onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        cancelTimers()
        tracking = true
        didTriggerHold = false
        pressOrigin = event.locationInWindow
        setPressed(true)

        guard onHold != nil else { return }

        let grace = DispatchWorkItem { [weak self] in
            guard let self, self.tracking, !self.didTriggerHold else { return }
            self.setHolding(true)
        }
        graceWork = grace
        DispatchQueue.main.asyncAfter(deadline: .now() + graceDelay, execute: grace)

        let hold = DispatchWorkItem { [weak self] in
            guard let self, self.tracking, !self.didTriggerHold else { return }
            self.didTriggerHold = true
            self.tracking = false
            self.graceWork?.cancel()
            self.graceWork = nil
            self.holdWork = nil
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            self.setHolding(false)
            self.setPressed(false)
            self.onHold?()
        }
        holdWork = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: hold)
    }

    // The adjacent new-tab button is just 2pt away. Allow hand jitter, not a drag across buttons.
    private func nearPress(_ event: NSEvent) -> Bool {
        let point = event.locationInWindow
        return hypot(point.x - pressOrigin.x, point.y - pressOrigin.y) <= 10
            && hitBounds.contains(convert(point, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        guard tracking, activeDrag != nil || !nearPress(event) else { return }
        guard let drag = activeDrag ?? drag, let point = event.panePoint else { resetTracking(); return }
        if activeDrag == nil {
            cancelTimers()
            activeDrag = drag
            setHolding(false)
            setPressed(false)
            cancellation.begin(in: window) { [weak self] in self?.resetTracking() }
        }
        drag.changed(.zero, point)
    }

    override func mouseUp(with event: NSEvent) {
        if let drag = activeDrag, let point = event.panePoint {
            activeDrag = nil
            resetTracking()
            drag.changed(.zero, point)
            drag.ended()
            return
        }
        let tap = tracking && !didTriggerHold && nearPress(event)
        resetTracking()
        if tap { onTap() }
    }

    private func setPressed(_ next: Bool) {
        guard isPressedState != next else { return }
        isPressedState = next
        onPressedChanged(next)
    }

    private func setHolding(_ next: Bool) {
        guard isHoldingState != next else { return }
        isHoldingState = next
        onHoldingChanged(next)
    }

    private func cancelTimers() {
        graceWork?.cancel()
        graceWork = nil
        holdWork?.cancel()
        holdWork = nil
    }

    private func resetTracking() {
        activeDrag?.cancelled()
        activeDrag = nil
        cancellation.stop()
        cancelTimers()
        tracking = false
        didTriggerHold = false
        setHolding(false)
        setPressed(false)
    }
}
