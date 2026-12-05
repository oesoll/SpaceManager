import AppKit
import GhosttyTerminal
import Testing
@testable import SpaceManager

@MainActor
struct PaneHoverIntentTests {
    @Test func flyoverAndCancelledHoverNeverStealInputFromLatestPane() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        let initial = GhosttyTerminalView(frame: .zero)
        let crossed = GhosttyTerminalView(frame: .zero)
        let withdrawn = GhosttyTerminalView(frame: .zero)
        let latest = GhosttyTerminalView(frame: .zero)
        [initial, crossed, withdrawn, latest].forEach { content.addSubview($0) }
        defer { window.contentView = nil }
        initial.focusTerminal()
        try #require(window.firstResponder === initial)

        let flyover = PaneHoverIntent()
        let cancelled = PaneHoverIntent()
        let settled = PaneHoverIntent()
        var focusRequests: [GhosttyTerminalView] = []
        func focus(_ pane: GhosttyTerminalView) {
            pane.focusTerminal()
            focusRequests.append(pane)
        }

        flyover.update(inside: true) { focus(crossed) }
        flyover.update(inside: false, focus: nil)
        cancelled.update(inside: true) { focus(withdrawn) }
        cancelled.cancel()
        let clock = ContinuousClock()
        let entered = clock.now
        var delay: Duration?
        var focusAtDeadline: Bool?
        // Compare ordering on the same queue: when another native test occupies the
        // main thread, wall time includes that stall for both the hover and its deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(70)) {
            focusAtDeadline = window.firstResponder === latest
        }
        settled.update(inside: true) {
            focus(latest)
            delay = entered.duration(to: clock.now)
        }
        #expect(window.firstResponder === initial, "Entering must not synchronously take input")

        // Give all three requests time to fire, including the old 80 ms dwell.
        try await clock.sleep(until: entered.advanced(by: .milliseconds(120)))
        let elapsed = try #require(delay, "The settled pane never requested input")
        print("pane hover → Ghostty first responder: \(elapsed)")
        #expect(focusAtDeadline == true, "The 70 ms deadline ran before the settled pane took input")
        #expect(focusRequests.map(ObjectIdentifier.init) == [ObjectIdentifier(latest)])
        #expect(window.firstResponder === latest)
    }
}
