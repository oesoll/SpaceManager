import AppKit
import SwiftUI
import XCTest
@testable import SpaceManager

@MainActor
final class WaitingSidebarTests: XCTestCase {
    private let first = Date(timeIntervalSince1970: 1_700_000_000)
    private func agent(at date: Date) -> WaitingEntry {
        .agent(PeerAgent(id: "design", name: "디자인 담당", host: "mac", target: "sm:design",
                         state: .blocked, since: date))
    }

    func testDismissalPersistsAndOnlyMatchesTheSameOccurrence() throws {
        let store = AttentionStore()
        let args = ["host": "mac", "key": "decision", "title": "질문", "message": "검토해 주세요"]
        let item = try store.post(args, now: first)
        let notice = WaitingEntry.notice(item)
        let blocked = agent(at: first)
        var hidden = WaitingDismissals(rawValue: Data())
        hidden.dismiss(notice, current: [notice, blocked])
        hidden.dismiss(blocked, current: [notice, blocked])
        let reloaded = WaitingDismissals(rawValue: hidden.rawValue)
        XCTAssertTrue(reloaded.contains(.question(item)))
        XCTAssertTrue(reloaded.contains(blocked))
        XCTAssertEqual(store.items, [item])
        let later = first.addingTimeInterval(120)
        let next = try store.post(args, now: later)
        XCTAssertFalse(reloaded.contains(.notice(next)))
        XCTAssertFalse(reloaded.contains(agent(at: later)))
    }

    func testClickingDismissCollapseAndHide() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        _ = NSApplication.shared
        let suite = "WaitingSidebarClicks." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notice = WaitingEntry.notice(try AttentionStore().post(
            ["host": "mac", "key": "notice", "title": "기획 담당", "message": "검토해 주세요"], now: first))
        let peer = agent(at: first)
        var hidden = false
        let view = WaitingSection(entries: [notice, peer], hide: { hidden = true })
            .defaultAppStorage(defaults)
            .frame(width: 208, height: 180, alignment: .top)
        let size = NSRect(x: 80, y: 80, width: 208, height: 180)
        let window = NSWindow(contentRect: size, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        defer { window.close() }
        window.orderFrontRegardless()
        window.makeKey()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        func click(_ x: CGFloat, fromTop y: CGFloat) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type,
                    location: NSPoint(x: x, y: size.height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        }
        // Bottom dock (12/29 upstream merge): inset 8, header 30 = [collapse 22 | open list | hide 24],
        // hairline 1, rows 24 tall from y 35 with a trailing 18 pt dismiss button.
        try click(187, fromTop: 47)
        let saved = try XCTUnwrap(defaults.data(forKey: "sidebar.dismissedWaiting"))
        let dismissals = WaitingDismissals(rawValue: saved)
        XCTAssertTrue(dismissals.contains(notice))
        XCTAssertFalse(dismissals.contains(peer))
        try click(19, fromTop: 15)
        XCTAssertTrue(defaults.bool(forKey: "sidebar.waitingCollapsed"))
        try click(19, fromTop: 15)
        XCTAssertFalse(defaults.bool(forKey: "sidebar.waitingCollapsed"))
        try click(188, fromTop: 15)
        XCTAssertTrue(hidden)
    }

    func testSectionRendersCollapsedAndDismissedAtSidebarWidth() throws {
        _ = NSApplication.shared
        let suite = "WaitingSidebarTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let peer = agent(at: first)
        let notice = WaitingEntry.notice(try AttentionStore().post(
            ["host": "mac", "key": "notice", "title": "기획 담당", "message": "자료를 확인해 주세요"], now: first))
        let entries = [notice, peer]
        func render(_ name: String) throws -> Int {
            let view = WaitingSection(entries: entries, hide: {})
                .defaultAppStorage(defaults)
                .frame(width: 208)
                .padding(1)
                .background(Color(Chrome.sidebar))
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            if let path = ProcessInfo.processInfo.environment["SM_WAITING_EVIDENCE"] {
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
            XCTAssertEqual(image.width, 210)
            return image.height
        }
        let full = try render("expanded")
        var hidden = WaitingDismissals(rawValue: Data())
        hidden.dismiss(notice, current: entries)
        defaults.set(hidden.rawValue, forKey: "sidebar.dismissedWaiting")
        let one = try render("dismissed")
        defaults.set(true, forKey: "sidebar.waitingCollapsed")
        let collapsed = try render("collapsed")
        XCTAssertGreaterThan(full, one)
        XCTAssertGreaterThan(one, collapsed)
        // Collapsed leaves only the dock header (30) above its bottom inset, plus the 1 pt padding each side.
        XCTAssertLessThanOrEqual(collapsed, 30 + Int(Sidebar.listInset) + 2)
        print("Waiting section heights at 208 pt: expanded=\(full) dismissed=\(one) collapsed=\(collapsed)")
    }
}
