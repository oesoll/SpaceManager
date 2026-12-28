import AppKit
import SwiftUI
import XCTest
@testable import SpaceManager

@MainActor
final class TrafficLightLayoutTests: XCTestCase {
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
        let header: CGFloat = 48
        let root = NSHostingView(rootView: VStack(spacing: 0) {
            HStack(spacing: 0) {
                IntegratedTrafficLights().frame(width: 58)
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

        // Only the window's own layout pass, as before drawing: the header view is not laid out by hand here.
        window.setFrame(NSRect(x: 0, y: 0, width: 920, height: 610), display: false)
        window.layoutIfNeeded()
        XCTAssertEqual(origins(), expected, "AppKit's titlebar re-tiling moved the traffic lights out of the header centre")
    }
}
