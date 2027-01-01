import AppKit
import SwiftUI
import XCTest
@testable import SpaceManager

@MainActor
final class WindowLayoutTests: XCTestCase {
    /// AppKit puts the traffic lights back at its titlebar spot (9, 9) when the window resizes, even while they sit
    /// in the window header. They must return to the header's vertical centre. The window is never shown.
    func testTrafficLightsStayCenteredInTheHeaderAfterAppKitRetilesThem() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        let header = WorkspaceTabStrip.height
        let root = NSHostingView(rootView: VStack(spacing: 0) {
            HStack(spacing: 0) {
                IntegratedTrafficLights().frame(width: WindowLayoutStyle.lightsWidth)
                Spacer()
            }
            .padding(.leading, 22)
            .frame(height: header)
            Color.clear
        }.ignoresSafeArea(.container, edges: .top))
        window.contentView = root
        root.layoutSubtreeIfNeeded()

        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        func origins() -> [CGPoint] { types.compactMap { window.standardWindowButton($0)?.frame.origin } }
        let close = try XCTUnwrap(window.standardWindowButton(.closeButton))
        XCTAssertTrue(close.superview is IntegratedTrafficLightNSView)
        let step = close.frame.width + 6
        let expected = (0..<3).map { CGPoint(x: CGFloat($0) * step, y: (header - close.frame.height) / 2) }
        XCTAssertEqual(origins(), expected)
        WindowSurfacePolicy.updateWindowControls(window)
        XCTAssertFalse(close.isHidden)

        // Only the window's own layout pass, as before drawing: the header view is not laid out by hand here.
        window.setFrame(NSRect(x: 0, y: 0, width: 920, height: 610), display: false)
        window.layoutIfNeeded()
        XCTAssertEqual(origins(), expected, "AppKit's titlebar re-tiling moved the traffic lights out of the header centre")
    }

    func testMovingTabsCannotMoveFocusUnderAStationaryPointer() {
        let interaction = LayoutInteraction()
        let still = CGPoint(x: 322, y: 443)
        let moved = CGPoint(x: 322, y: 444)
        XCTAssertTrue(interaction.acceptsHover(at: still))
        interaction.windowLayoutChanged(pointer: still)
        XCTAssertFalse(interaction.acceptsHover(at: still))
        XCTAssertFalse(interaction.acceptsHover(at: still))
        XCTAssertTrue(interaction.acceptsHover(at: moved))
        XCTAssertTrue(interaction.acceptsHover(at: still))
    }

    func testSettingsPersistBothLayouts() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        _ = NSApplication.shared
        let suite = "WindowLayoutSettings-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = NSHostingView(rootView: WindowLayoutSettings().defaultAppStorage(defaults))
        let size = root.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.orderBack(nil)
        defer { window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(WindowLayoutStyle.initial, .top)
        for (x, layout) in [(0.75, WindowLayoutStyle.classic), (0.25, WindowLayoutStyle.top)] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: CGPoint(x: x * size.width, y: size.height * 0.55),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1)))
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            XCTAssertEqual(defaults.string(forKey: WindowLayoutStyle.preference), layout.rawValue)
        }
    }
}
