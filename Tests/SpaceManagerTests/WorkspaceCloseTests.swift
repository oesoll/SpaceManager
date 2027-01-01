import AppKit
import XCTest
@testable import SpaceManager

@MainActor
final class WorkspaceCloseTests: XCTestCase {
    private func isolatedState() throws -> AppState {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] else { throw XCTSkip("use scripts/test-isolated.sh") }
        try XCTSkipUnless(home.path != String(cString: getpwuid(getuid())!.pointee.pw_dir)
            && home == URL(fileURLWithPath: fixed).resolvingSymlinksInPath(), "use scripts/test-isolated.sh")
        let state = AppState(requestedWindowStateId: UUID())
        let id = state.windowStateId
        addTeardownBlock { @MainActor in WorkspaceStorage.shared.removeWindowState(id: id) }
        return state
    }

    func testClickThenCloseBeforeHostAcknowledgesFocus() throws {
        let state = try isolatedState()
        let root = LayoutNode.pane(id: "lead", size: 1).inserting("worker", beside: "lead", dir: .row)
            .inserting("lower", beside: "lead", dir: .col)
        func layout(zoom: String? = nil, other: Bool = true) -> WorkspaceLayout {
            let tabs: [WorkspaceLayout.Tab] = [
                .init(id: "main", name: "main", focus: "lead", zoom: zoom, root: root),
                .init(id: "other", name: "other", focus: "only", zoom: nil, root: .pane(id: "only", size: 1))]
            return WorkspaceLayout(workspace: "demo", host: "mac", cwd: "/", version: 1, activeTab: "main",
                tabs: other ? tabs : [tabs[1]], panes: ["lead": .init(session: "lead"), "lower": .init(session: "gem"),
                "worker": .init(session: "working"), "only": .init(session: nil, shell: true)])
        }
        let interaction = state.layoutInteraction
        interaction.focusOverrides["demo@mac"] = "lower"
        let action = try XCTUnwrap(state.focusedClose(in: layout()))
        XCTAssertEqual(action, .pane("lower"))
        XCTAssertEqual(action.contents(in: layout()), .init(ids: ["lower"], shells: []))
        XCTAssertEqual(state.focusedClose(in: layout(zoom: "worker")), .pane("worker"))
        state.showQuickSwitcher = true
        XCTAssertNil(state.focusedClose(in: layout()))
        state.showQuickSwitcher = false
        interaction.activeTabOverrides["demo@mac"] = "other"
        let unsplit = try XCTUnwrap(state.focusedClose(in: layout()))
        XCTAssertEqual(unsplit, .tab("other"))
        XCTAssertEqual(unsplit.contents(in: layout())?.shells, ["only"])
        XCTAssertNil(state.focusedClose(in: layout(other: false)))
        interaction.activeTabOverrides["demo@mac"] = nil
        interaction.focusOverrides["demo@mac"] = "vanished"
        XCTAssertNil(state.focusedClose(in: layout()))
    }

    func testWindowCloseReleasesClaimEvenIfSceneStaysAlive() throws {
        let old = try isolatedState()
        let id = old.windowStateId
        old.workspaces = [Workspace(rootPath: "/tmp/remote", remoteHost: "arch"), Workspace(rootPath: "/tmp/local")]
        old.selectWorkspace(old.workspaces[1])
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 900, height: 630),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let binding = WindowBindingNSView(appState: old, scanner: .shared, title: "test")
        window.contentView = binding
        XCTAssertTrue(ControlCommands.liveWindows().contains { $0.window === window })
        window.close()
        XCTAssertTrue(old.hasClosed)
        XCTAssertFalse(ControlCommands.liveWindows().contains { $0.state === old })
        var response: ControlResponse?
        ControlCommands.handle(.init(command: "window.focus", args: ["window": id.uuidString])) { response = $0 }
        XCTAssertEqual(response?.json["ok"] as? Bool, false)
        XCTAssertEqual(WindowOpener.newWindowID(), id)
        let reopened = AppState(requestedWindowStateId: id)
        XCTAssertEqual(reopened.windowStateId, id)
        XCTAssertEqual(reopened.workspaces.map(\.id), old.workspaces.map(\.id))
        XCTAssertEqual(reopened.selectedWorkspace?.id, old.workspaces[1].id)
        XCTAssertFalse(old.storage.closedWindowIDs.contains(id))
        old.selectWorkspace(old.workspaces[0])
        old.windowDidClose()
        XCTAssertEqual(old.storage.windowStates.first { $0.id == id }?.selectedWorkspaceId, reopened.selectedWorkspace?.id)
        XCTAssertNil(old.storage.claimWindowState(id: id))
        withExtendedLifetime(reopened) {}
    }

    func testEmptyRestoreDoesNotClaimOrDiscardRealSidebar() throws {
        let state = try isolatedState()
        state.workspaces = [Workspace(rootPath: "/tmp/work")]
        state.windowDidClose()
        let storage = state.storage
        let emptyID = UUID()
        storage.updateWindowState(WindowState(id: emptyID, selectedWorkspaceId: nil, workspaces: []))
        let empty = AppState(requestedWindowStateId: emptyID)
        XCTAssertTrue(empty.shouldCloseOnAppearance)
        XCTAssertTrue(empty.workspaces.isEmpty)
        empty.windowDidClose()
        XCTAssertFalse(storage.containsWindowState(id: emptyID))
        XCTAssertEqual(storage.closedWindowIDs.last, state.windowStateId)
        XCTAssertTrue(storage.unclaimedWindowStates().contains { $0.id == state.windowStateId })
    }
}
