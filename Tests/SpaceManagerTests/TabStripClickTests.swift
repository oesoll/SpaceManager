import AppKit
import SwiftUI
import XCTest
@testable import SpaceManager

/// 탭 칩을 한 번 누르면 곧바로 골라져야 한다. 두 번 누르기(이름 바꾸기)와 한 번 누르기를 차례로 걸면
/// SwiftUI가 한 번 누른 것을 더블클릭 간격만큼 붙들어, 탭을 누를 때마다 늦었다(SEOL 10/31).
@MainActor
final class TabStripClickTests: XCTestCase {
    func testTopPaneGripOwnsTheDragEvenInsideTheTransparentTitlebar() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 450, height: 320),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.alphaValue = 0
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let grip = PaneGrabView(frame: NSRect(x: 120, y: content.bounds.maxY - 8, width: 220, height: 8))
        var clicks = 0, ended = 0
        var delta: CGSize?
        grip.handlers = PaneDragHandlers(changed: { delta = $0; _ = $1 }, ended: { ended += 1 })
        grip.onClick = { clicks += 1 }
        content.addSubview(grip)
        window.orderBack(nil)
        let oldFrame = window.frame
        let first = NSPoint(x: grip.frame.midX, y: grip.frame.midY)
        XCTAssertTrue(content.hitTest(first) === grip)
        XCTAssertFalse(grip.mouseDownCanMoveWindow)
        func send(_ kind: NSEvent.EventType, dx: CGFloat, dy: CGFloat) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: .init(x: first.x + dx, y: first.y + dy),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try send(.leftMouseDown, dx: 0, dy: 0)
        try send(.leftMouseDragged, dx: 2, dy: -1)
        try send(.leftMouseUp, dx: 2, dy: -1)
        try send(.leftMouseDown, dx: 0, dy: 0)
        try send(.leftMouseDragged, dx: 72, dy: -100)
        try send(.leftMouseUp, dx: 72, dy: -100)
        XCTAssertEqual(clicks, 1)
        XCTAssertEqual(delta, CGSize(width: 72, height: 100))
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(window.frame, oldFrame)
        XCTAssertTrue(window.isMovableByWindowBackground)
    }

    func testPaneClicksUseOneMonitorAndPassThroughToTerminal() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let app = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 320, height: 220),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let terminal = NSView(frame: content.bounds)
        let input = PaneFocusMonitor.MonitorView(frame: content.bounds)
        var pressed = [String]()
        input.input = PaneFocusMonitor(frames: [
            "top": CGRect(x: 0, y: 0, width: 320, height: 106),
            "bottom": CGRect(x: 0, y: 114, width: 320, height: 106)
        ], notch: BottomNotch(left: 80, right: 60), onPress: { pressed.append($0) }, drag: { _ in
            XCTFail("regular click started a pane drag")
            return PaneDragHandlers(changed: { _, _ in }, ended: {})
        })
        content.addSubview(terminal)
        content.addSubview(input)
        window.orderBack(nil)
        for point in [NSPoint(x: 80, y: 140), NSPoint(x: 85, y: 80), NSPoint(x: 70, y: 110),
                      NSPoint(x: 40, y: 8), NSPoint(x: 296, y: 8)] {
            XCTAssertTrue(content.hitTest(point) === terminal)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                app.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
        XCTAssertEqual(pressed, ["top", "bottom"])
    }

    func testMenuOnlyPaneHandleLeavesTerminalClicksAndDragsAlone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let app = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 120, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let terminal = NSView(frame: content.bounds)
        let grab = PaneGrabView(frame: NSRect(x: 76, y: 56, width: 44, height: 24))
        grab.rightClickOnly = true
        grab.items = [.init(title: "Split") {}]
        content.addSubview(terminal)
        content.addSubview(grab)

        let point = NSPoint(x: 100, y: 62) // Below the old 8pt strip.
        for (kind, receiver) in [(NSEvent.EventType.leftMouseDown, terminal), (.leftMouseDragged, terminal), (.rightMouseDown, grab)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            app.postEvent(event, atStart: true)
            let next = app.nextEvent(matching: NSEvent.EventTypeMask(rawValue: 1 << kind.rawValue),
                                     until: Date(), inMode: .default, dequeue: true)
            XCTAssertEqual(next?.type, kind)
            XCTAssertTrue(content.hitTest(point) === receiver, "\(kind) should reach \(type(of: receiver))")
        }
    }

    func testOverflowKeepsBothAddActionsReachable() throws {
        _ = NSApplication.shared
        var events: [String] = []
        let tabs = (0..<20).map { WorkspaceTabStrip.Item(id: "t\($0)", name: "workspace-\($0)", isActive: $0 == 0) }
        let strip = WorkspaceTabStrip(items: tabs, onSelect: { _ in events.append("select") },
                                     onAddPane: { events.append("pane") }, onNewPresetTab: { events.append("preset") },
                                     onNewTab: { events.append("tab") }, maxWidth: 200)
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1200, width: 200, height: WorkspaceTabStrip.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: strip)
        window.orderBack(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        let width = try XCTUnwrap(window.contentView?.bounds.width)
        XCTAssertLessThanOrEqual(width, 200)
        for x in [width - 38, width - 12] {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 12), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(events, ["pane", "tab"])
    }

    func testPlusShortClickAddsPaneAndHoldOpensOnlyPresetTab() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        var events: [String] = []
        let strip = WorkspaceTabStrip(items: [], onSelect: { _ in },
                                      onAddPane: { events.append("pane") },
                                      onNewPresetTab: { events.append("preset") })
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 120, height: WorkspaceTabStrip.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: strip)
        NSApp.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        window.makeKey()
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        let center = NSPoint(x: window.contentView!.bounds.midX, y: WorkspaceTabStrip.height / 2)
        func send(_ type: NSEvent.EventType, at point: NSPoint = center) {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }

        // Realistic short click with minor pointer jitter must commit immediately.
        send(.leftMouseDown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        send(.leftMouseDragged, at: NSPoint(x: center.x + 3, y: center.y + 1))
        send(.leftMouseUp, at: NSPoint(x: center.x + 3, y: center.y + 1))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(events, ["pane"])

        // Dragging outside hit hysteresis cancels without triggering either tap or hold.
        send(.leftMouseDown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        send(.leftMouseDragged, at: NSPoint(x: center.x + 24, y: center.y))
        send(.leftMouseUp, at: NSPoint(x: center.x + 24, y: center.y))
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        XCTAssertEqual(events, ["pane"], "dragging away must cancel both tap and hold")

        // Returning to the button after a cancelled drag must not revive it.
        send(.leftMouseDown)
        send(.leftMouseDragged, at: NSPoint(x: center.x + 24, y: center.y))
        send(.leftMouseUp)
        XCTAssertEqual(events, ["pane"])

        // Holding triggers preset tab before mouse-up, and releasing must not also add a pane.
        send(.leftMouseDown)
        let deadline = Date().addingTimeInterval(1)
        while events.count < 2 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(events, ["pane", "preset"], "holding + must open the new tab before release")
        send(.leftMouseUp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(events, ["pane", "preset"], "releasing a hold must not add a pane too")
    }

    func testSingleClickSelectsWithoutWaitingForDoubleClick() throws {
        // 클릭이 SwiftUI 제스처까지 가려면 창이 화면에 떠 있어야 한다 — 다른 화면 시험처럼 따로 켠다.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        var selectedAt: Date?
        let strip = WorkspaceTabStrip(
            items: [.init(id: "t-eng", name: "engine", isActive: false)],
            onSelect: { _ in selectedAt = Date() },
            onRename: { _, _ in },
            onAddPane: {},
            onNewPresetTab: {})
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 300, height: WorkspaceTabStrip.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: strip)
        NSApp.setActivationPolicy(.accessory)
        window.level = .floating
        window.orderFrontRegardless()
        window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        let point = NSPoint(x: 24, y: WorkspaceTabStrip.height / 2)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let clickedAt = Date()
        window.sendEvent(event(.leftMouseDown))
        window.sendEvent(event(.leftMouseUp))
        let deadline = Date().addingTimeInterval(2)
        while selectedAt == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

        let delay = try XCTUnwrap(selectedAt, "the click never selected the tab").timeIntervalSince(clickedAt)
        print("tab chip click → select", Int(delay * 1000), "ms (double-click interval", Int(NSEvent.doubleClickInterval * 1000), "ms)")
        XCTAssertLessThan(delay, 0.1, "a single click waited for a possible double click")
        window.close()
    }
}
