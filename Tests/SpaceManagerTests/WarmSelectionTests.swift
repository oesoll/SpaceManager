import AppKit
import SwiftUI
import XCTest
@testable import SpaceManager

final class WarmSelectionTests: XCTestCase {
    @MainActor
    func testWarmWorkspaceClick() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let home = try isolatedHome()

        let host = PeerDirectory.shared.localHostName
        let layouts = home.appendingPathComponent(".smux/state/sm/workspaces")
        try FileManager.default.createDirectory(at: layouts, withIntermediateDirectories: true)
        let states = (0..<3).map { window in
            let state = TimedState(requestedWindowStateId: UUID())
            state.workspaces = (0..<24).map { row in
                Workspace(rootPath: home.path, customName: "work-\(window)-\(row)", additionalProjects:
                    (0..<4).map { Project(path: home.appendingPathComponent("project-\($0)").path) })
            }
            state.selectWorkspace(state.workspaces[0])
            return state
        }
        let state = states[0]
        for workspace in state.workspaces.prefix(2) {
            let name = workspace.effectiveLayoutName
            let json = """
            {"schema":1,"workspace":"\(name)","host":"\(host)","cwd":"\(home.path)","version":1,"active_tab":"main",
             "tabs":[{"id":"main","name":"Main","focus":"a","root":{"dir":"row","children":[{"pane":"a","size":0.5},{"pane":"b","size":0.5}]}}],
             "panes":{"a":{"session":null,"shell":true},"b":{"session":null,"shell":true}}}
            """
            try json.write(to: layouts.appendingPathComponent(name + ".json"), atomically: true, encoding: .utf8)
        }
        state.layoutTerminals.makeSession = { _, _, _, workspace in
            TerminalSession(name: "zsh", workingDirectory: workspace.rootPath)
        }
        let window = WarmSelectionWindow(contentRect: NSRect(x: 40, y: 40, width: 1100, height: 760),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WarmSelectionRoot(state: state))
        NSApp.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer {
            window.close()
            for session in state.layoutTerminals.all { session.cleanup(force: true) }
        }
        try until("initial layout") { state.selectedLayout != nil && state.layoutTerminals.all.count == 2 }
        state.selectWorkspace(state.workspaces[1])
        try until("second layout") { state.layoutTerminals.all.count == 4 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        for index in 0..<12 {
            let row = index % 2
            let y = 760 - CGFloat(15 + 30 * row)
            let point = NSPoint(x: 70, y: y)
            let watch = WindowProbe.screenRect(CGRect(x: 20, y: window.frame.height - y - 5, width: 18, height: 10), in: window)
            var report: [String: Any]?
            FrameProbe.run(window: window, seconds: 0.8, action: {
                for eventType in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: eventType, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                }
            }, watch: watch) { report = $0 }
            try until("native frame probe") { report != nil }
            XCTAssertEqual(state.selectedWorkspace?.id, state.workspaces[row].id)
            XCTAssertNotNil(report?["visible_after"], "no changed frame from the row's selected background")
            print("warm-click", index, "handler_ms", state.handlerMS, "visible_ms", report?["visible_after"] ?? "-",
                  "max_gap_ms", report?["max"] ?? "-")
        }
        withExtendedLifetime(states) {}
    }

    @MainActor
    func testRapidSelectionIsRestoredAfterIdleAndOnQuit() throws {
        let home = try isolatedHome()
        let state = AppState(requestedWindowStateId: UUID())
        state.workspaces = ["one", "two", "three"].map { Workspace(rootPath: home.path, customName: $0) }
        let file = home.appendingPathComponent(".space-manager/window-states.json")
        func restoredSelection() -> UUID? {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return (try? decoder.decode([WindowState].self, from: Data(contentsOf: file)))?
                .first { $0.id == state.windowStateId }?.selectedWorkspaceId
        }
        state.selectWorkspace(state.workspaces[0])
        state.persistWindowState()
        state.selectWorkspace(state.workspaces[1])
        state.selectWorkspace(state.workspaces[2])
        XCTAssertEqual(state.selectedWorkspace?.id, state.workspaces[2].id)
        XCTAssertEqual(restoredSelection(), state.workspaces[0].id, "an input handler rewrote the restore file")
        try until("the final idle selection was not saved") { restoredSelection() == state.workspaces[2].id }

        state.selectWorkspace(state.workspaces[0])
        state.selectWorkspace(state.workspaces[1])
        defer { AppTermination.isTerminating = false }
        _ = AppDelegate().applicationShouldTerminate(NSApplication.shared)
        XCTAssertEqual(restoredSelection(), state.workspaces[1].id, "quit before the debounce lost the final selection")
    }

    @MainActor
    func testRapidKeyboardTabBeatsOlderFocusAndItsWatchFrame() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let home = try isolatedHome()
        let workspace = Workspace(rootPath: home.path, customName: "warm-tabs")
        let host = PeerDirectory.shared.localHostName
        let key = LayoutDirectory.key(workspace: workspace.effectiveLayoutName, host: host)
        let state = AppState(requestedWindowStateId: UUID())
        state.workspaces = [workspace]
        state.selectWorkspace(workspace)
        let folder = home.appendingPathComponent(".smux/state/sm/workspaces")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let layoutFile = folder.appendingPathComponent("warm-tabs.json")
        func layoutJSON(_ active: String, version: Int) -> String {
            """
            {"schema":1,"workspace":"warm-tabs","host":"\(host)","cwd":"\(home.path)","version":\(version),"active_tab":"\(active)",
             "tabs":[{"id":"one","name":"One","focus":"a","root":{"pane":"a","size":1}},
                     {"id":"two","name":"Two","focus":"b","root":{"pane":"b","size":1}}],
             "panes":{"a":{"session":null,"shell":true},"b":{"session":"held","shell":false}}}
            """
        }
        try layoutJSON("one", version: 0).write(to: layoutFile, atomically: true, encoding: .utf8)
        state.layoutTerminals.makeSession = { _, _, _, workspace in
            TerminalSession(name: "zsh", workingDirectory: workspace.rootPath)
        }
        let stub = URL(fileURLWithPath: SessionLayer.executable)
        try FileManager.default.createDirectory(at: stub.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldStarted = home.appendingPathComponent("old-started")
        let releaseOld = home.appendingPathComponent("release-old")
        let newStarted = home.appendingPathComponent("new-started")
        let releaseNew = home.appendingPathComponent("release-new")
        let script = """
        #!/bin/sh
        set -eu
        wait_for() {
          n=0
          while [ ! -f "$1" ]; do
            n=$((n+1)); [ "$n" -lt 600 ] || exit 1
            sleep .01
          done
        }
        case "$1/$2/$3" in
          focus/b/*)
            touch '\(oldStarted.path)'
            wait_for '\(releaseOld.path)'
            printf '%s' '\(layoutJSON("two", version: 2))' > '\(layoutFile.path).old'
            mv '\(layoutFile.path).old' '\(layoutFile.path)'
            printf '{"version":2}'
            ;;
          tab/select/one)
            touch '\(newStarted.path)'
            wait_for '\(releaseNew.path)'
            printf '%s' '\(layoutJSON("one", version: 3))' > '\(layoutFile.path).new'
            mv '\(layoutFile.path).new' '\(layoutFile.path)'
            printf '{"version":3}'
            ;;
          *) exit 1 ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        defer {
            try? "".write(to: releaseOld, atomically: true, encoding: .utf8)
            try? "".write(to: releaseNew, atomically: true, encoding: .utf8)
            try? FileManager.default.removeItem(at: stub)
            try? FileManager.default.removeItem(at: layoutFile)
        }

        let window = WarmSelectionWindow(contentRect: NSRect(x: 40, y: 40, width: 1100, height: 760),
                                         styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WarmSelectionRoot(state: state))
        NSApp.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer {
            window.close()
            for session in state.layoutTerminals.all { session.cleanup(force: true) }
        }
        try until("tab one rendered") { state.layoutTerminals.all.first?.terminalView?.window === window }
        try layoutJSON("two", version: 1).write(to: layoutFile, atomically: true, encoding: .utf8)
        LayoutDirectory.shared.reloadLocal()
        try until("both tabs rendered") {
            state.layoutTerminals.all.filter { $0.terminalView?.window === window }.count == 2
        }
        let initial = try XCTUnwrap(state.selectedLayout)
        let oldTerminal = try XCTUnwrap(state.layoutTerminals.session(for: "b", in: initial, workspace: workspace).terminalView)

        // Enter the old view's responder path and the same selector used by ⌘1
        // without giving the queued responder request a run-loop turn.
        window.recordResponders = true
        state.reveal(session: RevealTarget(name: "held", host: host), in: workspace, layoutKey: key, pane: "b") { _ in }
        state.selectTab(at: 0)
        XCTAssertEqual(state.displayedTab(of: initial)?.id, "one")
        try until("older focus reached session layer") { FileManager.default.fileExists(atPath: oldStarted.path) }
        let newSession = state.layoutTerminals.session(for: "a", in: initial, workspace: workspace)
        try until("new tab owns key input while old focus command is blocked") {
            guard let terminal = newSession.terminalView else { return false }
            return window.firstResponder === terminal
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: newStarted.path), "new command ran before older focus finished")
        XCTAssertFalse(window.responderAttempts.contains(ObjectIdentifier(oldTerminal)), "hidden tab requested first responder")
        try "".write(to: releaseOld, atomically: true, encoding: .utf8)
        try until("older focus was observed on disk") { state.selectedLayout?.version == 2 }
        XCTAssertEqual(state.selectedLayout.flatMap { state.displayedTab(of: $0)?.id }, "one")
        XCTAssertTrue(window.firstResponder === newSession.terminalView)
        try "".write(to: releaseNew, atomically: true, encoding: .utf8)
        try until("final selection restored from the layout file") { state.selectedLayout?.version == 3 }
        XCTAssertEqual(state.selectedLayout?.activeTab, "one")
        XCTAssertTrue(window.firstResponder === newSession.terminalView)
        XCTAssertFalse(window.responderAttempts.contains(ObjectIdentifier(oldTerminal)), "old watch frame reclaimed focus")
    }

    private func isolatedHome() throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let realHome = String(cString: getpwuid(getuid())!.pointee.pw_dir)
        try XCTSkipIf(home.path == realHome, "run through scripts/test-isolated.sh")
        return home
    }

    @MainActor
    private func until(_ description: String, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
        _ = try XCTUnwrap(condition() ? true : nil, description)
    }
}

private final class TimedState: AppState {
    var handlerMS = 0.0

    override func selectWorkspace(_ workspace: Workspace, caller: String = #fileID, line: Int = #line) {
        let start = CACurrentMediaTime()
        super.selectWorkspace(workspace, caller: caller, line: line)
        handlerMS = (CACurrentMediaTime() - start) * 1000
    }
}

private final class WarmSelectionWindow: NSWindow {
    var recordResponders = false
    var responderAttempts: [ObjectIdentifier] = []

    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if recordResponders, let responder { responderAttempts.append(ObjectIdentifier(responder)) }
        return super.makeFirstResponder(responder)
    }
}

private struct WarmSelectionRoot: View {
    @ObservedObject var state: AppState
    @StateObject private var terminalLayout = TerminalLayoutTransition()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ScrollView { WorkspaceListView() }
                .frame(width: 184)
            TabSurfaceView()
        }
        .environmentObject(state)
        .environmentObject(terminalLayout)
    }
}
