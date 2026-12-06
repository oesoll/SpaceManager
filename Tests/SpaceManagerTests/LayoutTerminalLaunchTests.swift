import AppKit
import XCTest
@testable import SpaceManager

final class LayoutTerminalLaunchTests: XCTestCase {
    func testPlainShellUsesUnboundTabOrTargetsRequestedSplit() {
        XCTAssertEqual(LayoutTerminalLaunch.shell.arguments(at: .tab, cwd: "/work"),
                       ["tab", "new", "--focus"])
        XCTAssertEqual(LayoutTerminalLaunch.shell.arguments(at: .split(beside: "p-right", direction: .row), cwd: "/work"),
                       ["split", "p-right", "--right", "--focus", "--shell"])
        XCTAssertEqual(LayoutTerminalLaunch.shell.arguments(at: .split(beside: "p-down", direction: .col), cwd: "/work"),
                       ["split", "p-down", "--down", "--focus", "--shell"])
    }

    func testHarnessOptionsFollowSeparatorWithoutSwallowingWorkspaceScope() throws {
        let spec = AgentLaunchSpec(engine: .codex, modelID: "qa-model", effort: .high, name: "qa")
        let launch = LayoutTerminalLaunch.harness(spec).arguments(at: .split(beside: "p-test", direction: .row),
                                                                  cwd: "/workspace with spaces")
        let command = SessionLayer.layoutArguments(launch, key: "qa@mac", host: "mac", localHost: "mac")
        let separator = try XCTUnwrap(command.firstIndex(of: "--"))
        XCTAssertEqual(Array(command[..<separator]), ["split", "p-test", "--right", "--focus", "--spawn", "qa",
                                                       "--kind", "codex", "--cwd", "/workspace with spaces",
                                                       "--ws", "qa@mac", "--json"])
        XCTAssertEqual(Array(command[(separator + 1)...]), ["-m", "qa-model", "-c", "model_reasoning_effort=high"])
    }

    @MainActor
    func testShellSplitAndCancelPreserveOriginalPane() throws {
        let (state, layout, load) = try isolatedWorkspace()
        let original = try XCTUnwrap(layout.currentTab?.focus)
        state.beginLayoutSplit(.vertical, in: layout, beside: original)
        state.cancelLayoutSplit()
        XCTAssertEqual(try load(), layout)

        state.beginLayoutSplit(.vertical, in: layout, beside: original)
        let picker = try XCTUnwrap(state.layoutInteraction.pendingContext)
        state.launchTerminal(.shell, in: layout, context: picker)
        try until { state.layoutInteraction.pending == nil || picker.error != nil }
        XCTAssertNil(picker.error)
        let updated = try load()
        let tab = try XCTUnwrap(updated.currentTab)
        let shell = try XCTUnwrap(tab.focus)
        XCTAssertEqual(updated.tabs.map(\.id), layout.tabs.map(\.id))
        XCTAssertEqual(tab.root, .split(dir: .col, children: [
            .pane(id: original, size: 0.5), .pane(id: shell, size: 0.5)
        ], size: 1))
        XCTAssertEqual(updated.panes[original], layout.panes[original])
        XCTAssertEqual(updated.panes[shell], .init(session: nil, shell: true))
        let workspace = try XCTUnwrap(state.selectedWorkspace)
        let terminal = state.layoutTerminals.session(for: shell, in: updated, workspace: workspace)
        XCTAssertEqual(terminal.workingDirectory, workspace.rootPath)
        XCTAssertTrue(TerminalSession.launchArguments(attachment: terminal.attachment, remoteHost: terminal.remoteHost,
                                                      workingDirectory: terminal.workingDirectory).isEmpty)
    }

    @MainActor
    func testShellPaneAcceptsInputInTheWorkspace() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["SM_SHELL_IO"] == "1" && env["ZDOTDIR"] != nil, "use a temporary ZDOTDIR and SM_SHELL_IO=1")
        let (state, layout, load) = try isolatedWorkspace()
        let workspace = try XCTUnwrap(state.selectedWorkspace)
        state.beginLayoutSplit(.horizontal, in: layout)
        let picker = try XCTUnwrap(state.layoutInteraction.pendingContext)
        state.launchTerminal(.shell, in: layout, context: picker)
        try until { state.layoutInteraction.pending == nil || picker.error != nil }
        XCTAssertNil(picker.error)
        let updated = try load()
        let pane = try XCTUnwrap(updated.currentTab?.focus)
        let terminal = state.layoutTerminals.session(for: pane, in: updated, workspace: workspace)
        let window = NSWindow(contentRect: NSRect(x: -2200, y: -1200, width: 640, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { terminal.cleanup(); window.close() }
        let view = terminal.getOrCreateTerminal()
        window.contentView = view
        window.orderBack(nil)
        try until { view.isProcessRunning && view.foregroundProcessIdentifier != nil }
        // The echoed input must not itself contain the expected output.
        XCTAssertTrue(view.write(Data("printf 'sm-qa-%d:%s\\n' $((7*8)) \"$SM_PANE_ID\"\r".utf8)))
        try until { view.readText(lastLines: 20)?.contains("sm-qa-56:\(pane)") == true }
    }

    @MainActor
    func testPresetTabIsCreatedOnceAndDismissalLeavesItUnbound() throws {
        let (state, layout, load) = try isolatedWorkspace()

        state.openLayoutPresetTab(in: layout)
        state.openLayoutPresetTab(in: layout)
        try until { !state.layoutInteraction.isOpeningPresetTab }
        let destination = try XCTUnwrap(state.layoutInteraction.pendingLayoutPreset, state.layoutInteraction.presetTabError ?? "")
        let updated = try load()
        let tab = try XCTUnwrap(updated.currentTab)
        XCTAssertEqual(destination.workspaceKey, "\(layout.workspace)@\(layout.host)")
        XCTAssertEqual(destination.tabID, tab.id)
        XCTAssertEqual(updated.tabs.filter { $0.id != destination.tabID }, layout.tabs)
        let pane = try XCTUnwrap(tab.root.paneIDs.first)
        XCTAssertEqual(tab.root.paneIDs.count, 1)
        XCTAssertEqual(updated.panes[pane], .init(session: nil, shell: true))
        XCTAssertTrue(layout.panes.allSatisfy { updated.panes[$0.key] == $0.value })

        state.dismissLayoutPreset(destination)
        XCTAssertNil(state.layoutInteraction.pendingLayoutPreset)
        XCTAssertEqual(try load(), updated)
    }

    @MainActor
    private func isolatedWorkspace() throws -> (AppState, WorkspaceLayout, () throws -> WorkspaceLayout) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let realHome = String(cString: getpwuid(getuid())!.pointee.pw_dir)
        guard let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] else {
            throw XCTSkip("run through scripts/test-isolated.sh")
        }
        let sandbox = URL(fileURLWithPath: fixed).resolvingSymlinksInPath()
        try XCTSkipUnless(home.resolvingSymlinksInPath().path == sandbox.path && NSHomeDirectory() != realHome
                          && URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path == sandbox.path,
                          "run through scripts/test-isolated.sh")
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let cli = repo.appendingPathComponent("bin/sm-session")
        let peer = repo.appendingPathComponent("peer/bin")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path)
                          && FileManager.default.fileExists(atPath: peer.appendingPathComponent("peer_core.py").path),
                          "requires the session CLI and peer checkout")
        let wrapper = URL(fileURLWithPath: SessionLayer.executable)
        let ownsWrapper = !FileManager.default.fileExists(atPath: wrapper.path)
        if ownsWrapper {
            try FileManager.default.createDirectory(at: wrapper.deletingLastPathComponent(), withIntermediateDirectories: true)
            let host = PeerDirectory.shared.localHostName
            let config = home.appendingPathComponent("layout-test-peer-config")
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try host.write(to: config.appendingPathComponent("hostname"), atomically: true, encoding: .utf8)
            try """
            #!/bin/sh
            export HOME=\(home.path.shQuoted)
            export SM_STATE="$HOME/.smux/state/sm"
            export PEER_STATE="$HOME/layout-test-peer-state"
            export PEER_CONFIG=\(config.path.shQuoted)
            export PYTHONPATH=\(peer.path.shQuoted)
            unset SM_WORKSPACE PEER_NAME PEER_HOLD_SOCK SM_PANE_ID
            exec \(cli.path.shQuoted) "$@"
            """.write(to: wrapper, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
            addTeardownBlock { try FileManager.default.removeItem(at: wrapper) }
        }
        let workspace = Workspace(rootPath: home.path, customName: "layout-test-" + UUID().uuidString.lowercased())
        let name = workspace.effectiveLayoutName
        _ = try SessionLayer.runSync(["ws", "new", name, "--cwd", home.path, "--no-app", "--json"]).get()
        let layoutFile = home.appendingPathComponent(".smux/state/sm/workspaces/\(name).json")
        addTeardownBlock { try FileManager.default.removeItem(at: layoutFile) }
        let state = AppState(requestedWindowStateId: UUID())
        state.workspaces = [workspace]
        state.selectWorkspace(workspace)
        let load = { try WorkspaceLayout.decode(Data(contentsOf: layoutFile)) }
        return (state, try load(), load)
    }

    @MainActor
    private func until(_ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        _ = try XCTUnwrap(condition() ? true : nil, "layout command did not settle")
    }
}
