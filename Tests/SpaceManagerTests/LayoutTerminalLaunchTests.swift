import SwiftUI
import AppKit
import XCTest
@testable import SpaceManager

final class LayoutTerminalLaunchTests: XCTestCase {
    func testLargeDiagnosticsDoNotBlockTheLayoutReply() throws {
        let child = Process(), output = Pipe(), errors = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "/usr/bin/head -c 1048576 /dev/zero >&2 && printf 'reply'"]
        child.standardOutput = output
        child.standardError = errors
        try child.run()
        let (data, diagnostics) = try CommandPipes.read(output: output, errors: errors)
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0)
        XCTAssertEqual(diagnostics.count, 1_048_576)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "reply")
    }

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
    func testNewTabPickerPreservesTheMountedTerminal() throws {
        let (state, layout, _) = try isolatedWorkspace()
        state.layoutTerminals.makeSession = { _, _, _, workspace in
            TerminalSession(name: "zsh", workingDirectory: workspace.rootPath)
        }
        let window = NSWindow(contentRect: NSRect(x: -2600, y: -1600, width: 980, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TabSurfaceView().environmentObject(state)
            .environmentObject(TerminalLayoutTransition()))
        window.orderBack(nil)
        defer {
            window.close()
            for session in state.layoutTerminals.all { session.cleanup(force: true) }
        }
        try until { state.layoutTerminals.all.first?.terminalView?.window === window }
        let terminal = try XCTUnwrap(state.layoutTerminals.all.first?.terminalView)
        let host = try XCTUnwrap(terminal.superview)
        for _ in 0..<2 {
            state.beginLayoutNewTab(in: layout)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            XCTAssertTrue(host.window === window, "selecting a new tab must not unmount the old one")
            XCTAssertFalse(terminal.isShown)
            XCTAssertTrue(state.displayedLayoutPanes().isEmpty)
            state.cancelLayoutSplit()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            XCTAssertTrue(terminal.superview === host)
            XCTAssertTrue(terminal.isShown)
        }
    }

    func testPickerReplacementOnlySkipsAResizeForTheSameSlot() {
        let original = LayoutNode.pane(id: "a", size: 1)
        let preview = LayoutTabView.Shape(root: original.inserting("pending", beside: "a", dir: .row),
                                          zoom: nil, placeholder: "pending")
        let actual = original.inserting("b", beside: "a", dir: .row)
        let other = original.inserting("b", beside: "a", dir: .col)
        XCTAssertTrue(LayoutTabView.Shape(root: actual, zoom: nil, placeholder: nil).replacesPicker(in: preview))
        for changed in [original, other, actual.swappingPanes("a", "b")] {
            XCTAssertFalse(LayoutTabView.Shape(root: changed, zoom: nil, placeholder: nil).replacesPicker(in: preview))
        }
    }

    @MainActor
    func testNewTabSwitchesDirectlyFromPickerToLoadedTab() throws {
        let (state, layout, load) = try isolatedWorkspace()
        state.beginLayoutNewTab(in: layout)
        let picker = try XCTUnwrap(state.layoutInteraction.pendingContext)
        state.beginLayoutNewTab(in: layout)
        XCTAssertTrue(state.layoutInteraction.pendingContext === picker)
        state.launchTerminal(.shell, in: layout, context: picker)
        XCTAssertEqual(state.layoutInteraction.launchPreview, layout)
        try until { state.layoutInteraction.pendingTab == nil || picker.error != nil }
        XCTAssertNil(picker.error)
        let updated = try load()
        XCTAssertEqual(updated.tabs.count, layout.tabs.count + 1)
        let key = try XCTUnwrap(state.selectedWorkspace.map { state.layoutKey(for: $0) })
        XCTAssertEqual(LayoutDirectory.shared.layouts[key], updated)
        XCTAssertNil(state.layoutInteraction.launchPreview)
        XCTAssertNil(state.layoutInteraction.launchObservation)
        XCTAssertEqual(state.displayedTab(of: updated)?.id, updated.activeTab)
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
        // 빈 셸 패널도 재연결 시 같은 셸에 붙어야 한다(12/06부터 세션 층이 보관).
        XCTAssertEqual(terminal.attachment, .paneShell(pane: shell, workspace: updated.workspace, host: updated.host))
        let args = TerminalSession.launchArguments(attachment: terminal.attachment, remoteHost: terminal.remoteHost,
                                                   workingDirectory: terminal.workingDirectory)
        XCTAssertEqual(args.first, "-lc")
        XCTAssertTrue(try XCTUnwrap(args.last).contains("attach --pane-shell '\(shell)' --ws '\(updated.workspace)@\(updated.host)'"))
    }

    @MainActor
    func testFourWayPreviewAndTabMoveKeepOriginalSession() throws {
        let (state, initial, load) = try isolatedWorkspace()
        let anchor = try XCTUnwrap(initial.currentTab?.focus)
        for side in PaneSide.allCases {
            let layout = try load()
            state.chooseTerminalPlacement(TerminalPlacement(side), in: layout, beside: anchor)
            let draft = try XCTUnwrap(state.layoutInteraction.draft)
            let preview = draft.preview(in: try XCTUnwrap(layout.currentTab?.root))
            state.launchTerminal(.shell, in: layout, context: draft.context)
            try until { state.layoutInteraction.draft == nil || draft.context.error != nil }
            XCTAssertNil(draft.context.error)
            let after = try load()
            let moved = try XCTUnwrap(after.currentTab?.focus)
            XCTAssertEqual(after.currentTab?.root, preview.swappingPanes(draft.paneID, moved))
        }
        let layout = try load()
        let source = try XCTUnwrap(layout.currentTab)
        let pane = try XCTUnwrap(source.focus)
        state.movePane(pane, toTab: nil, in: layout)
        try until { (try? load().tabs.count) == 2 }
        let split = try load()
        XCTAssertEqual(split.currentTab?.root.paneIDs, [pane])
        XCTAssertEqual(split.panes, layout.panes)
        state.movePane(pane, toTab: source.id, in: split)
        try until { (try? load().tabs.count) == 1 }
        let returned = try load()
        XCTAssertEqual(returned.currentTab?.id, source.id)
        XCTAssertEqual(returned.currentTab?.focus, pane)
        XCTAssertEqual(returned.panes, layout.panes)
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
        defer { _ = view.write(Data("exit\r".utf8)) }
        do {
            try until { view.readText(lastLines: 20)?.contains("sm-qa-56:\(pane)") == true }
        } catch {
            XCTFail(view.readText(lastLines: 20) ?? "Missing terminal surface")
            throw error
        }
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

    func testClosePolicySeparatesShellLifetimeFromAgentVisibility() throws {
        let root = LayoutNode.pane(id: "a", size: 1).inserting("b", beside: "a", dir: .row)
        let layout = WorkspaceLayout(workspace: "ws", host: "mac", cwd: "/", version: 1, activeTab: "one",
            tabs: [.init(id: "one", name: "mixed", focus: "a", zoom: nil, root: root),
                   .init(id: "two", name: "agent", focus: "c", zoom: nil, root: .pane(id: "c", size: 1))],
            panes: ["a": .init(session: "held"), "b": .init(session: nil, shell: true), "c": .init(session: "work@arch")])
        XCTAssertEqual(LayoutClose.pane("a").contents(in: layout)?.shells, [])
        XCTAssertEqual(LayoutClose.pane("b").contents(in: layout)?.shells, ["b"])
        XCTAssertNil(LayoutClose.pane("c").contents(in: layout))
        XCTAssertEqual(LayoutClose.tab("one").contents(in: layout)?.shells, ["b"])
        XCTAssertEqual(LayoutClose.tab("two").contents(in: layout)?.shells, [])
        XCTAssertNil(LayoutClose.tab("stale").contents(in: layout))
    }

    func testNarrowOrShallowSlotDoesNotClipPicker() {
        for size in [CGSize(width: 690, height: 370), CGSize(width: 1480, height: 810)] {
            let area = CGRect(origin: .zero, size: size)
            for slot in [CGRect(x: size.width - 124, y: 0, width: 124, height: size.height),
                         CGRect(x: 0, y: size.height - 120, width: size.width, height: 120)] {
                let form = PickerGeometry(area: size, slot: slot)
                XCTAssertTrue(form.floating)
                XCTAssertTrue(area.contains(form.frame))
                XCTAssertEqual(form.frame.width, 426)
                XCTAssertLessThanOrEqual(form.frame.maxY, size.height - BottomNotch.height)
            }
        }
    }

    @MainActor
    func testRetargetingOneEditorPreservesTypedNameAndOriginalAnchor() throws {
        let (state, layout, load) = try isolatedWorkspace()
        let tab = try XCTUnwrap(layout.currentTab)
        XCTAssertNil(LayoutClose.tab(tab.id).contents(in: layout))
        let pane = try XCTUnwrap(tab.focus)
        let window = NSWindow(contentRect: NSRect(x: -2900, y: -1500, width: 808, height: 560),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        state.layoutTerminals.makeSession = { _, _, _, workspace in
            TerminalSession(name: "zsh", workingDirectory: workspace.rootPath)
        }
        window.contentView = NSHostingView(rootView: TabSurfaceView().environmentObject(state)
            .environmentObject(TerminalLayoutTransition()))
        window.orderBack(nil)
        defer { window.close(); for session in state.layoutTerminals.all { session.cleanup(force: true) } }
        try until { state.layoutTerminals.all.first?.terminalView?.window === window }
        state.beginLayoutSplit(.horizontal, in: layout, beside: pane)
        let draft = try XCTUnwrap(state.layoutInteraction.draft)
        func field(_ view: NSView) -> NSTextField? {
            if let text = view as? NSTextField, text.isEditable { return text }
            for child in view.subviews { if let text = field(child) { return text } }
            return nil
        }
        let content = try XCTUnwrap(window.contentView)
        try until { field(content) != nil }
        let name = try XCTUnwrap(field(content))
        XCTAssertTrue(window.makeFirstResponder(name))
        let editor = try XCTUnwrap(name.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("draft-보존", replacementRange: editor.selectedRange())
        for placement in TerminalPlacement.allCases {
            state.chooseTerminalPlacement(placement, in: layout)
            RunLoop.main.run(until: Date().addingTimeInterval(0.38))
            let current = try XCTUnwrap(state.layoutInteraction.draft)
            XCTAssertTrue(draft.context === current.context)
            XCTAssertEqual(draft.paneID, current.paneID)
            XCTAssertEqual(current.beside, pane)
            XCTAssertEqual(current.placement, placement)
            XCTAssertTrue(field(content) === name)
            XCTAssertEqual(name.stringValue, "draft-보존")
            XCTAssertTrue(name.currentEditor() === editor)
            XCTAssertFalse(state.mayFocusLayoutTab(tab.id, workspaceID: try XCTUnwrap(state.selectedWorkspace?.id),
                                                   layoutKey: current.workspaceKey))
            XCTAssertEqual(try load(), layout)
        }
        state.cancelLayoutSplit()
        XCTAssertNil(state.layoutInteraction.draft)
        XCTAssertEqual(try load(), layout)
    }

    @MainActor
    func testZoomParksOnlyTheSiblingAndDoesNotRebuildIt() throws {
        let (state, layout, load) = try isolatedWorkspace()
        let key = "\(layout.workspace)@\(layout.host)"
        let pane = try XCTUnwrap(layout.currentTab?.focus)
        _ = try SessionLayer.runSync(["split", pane, "--right", "--shell", "--ws", key, "--json"]).get()
        let split = try load()
        var created = 0
        state.layoutTerminals.makeSession = { _, _, _, workspace in
            created += 1
            return TerminalSession(name: "zsh", workingDirectory: workspace.rootPath)
        }
        let window = NSWindow(contentRect: NSRect(x: -2900, y: -1500, width: 924, height: 460),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TabSurfaceView().environmentObject(state)
            .environmentObject(TerminalLayoutTransition()))
        window.orderBack(nil)
        defer { window.close(); for session in state.layoutTerminals.all { session.cleanup(force: true) } }
        try until { state.layoutTerminals.all.filter { $0.terminalView?.window === window }.count == 2 }
        let sibling = try XCTUnwrap(state.layoutTerminals.all.first { $0.layoutPane?.0 != pane }?.terminalView)
        let host = try XCTUnwrap(sibling.superview)
        state.zoomLayoutPane(pane, in: split)
        try until { !sibling.isShown }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(host.window === window)
        XCTAssertEqual(state.layoutTerminals.all.filter { $0.terminalView?.isShown == true }.count, 1)
        state.zoomLayoutPane(pane, in: try load())
        try until { sibling.isShown }
        XCTAssertTrue(sibling.superview === host)
        XCTAssertEqual(created, 2)
    }

    @MainActor
    func testMoveToFineRequiresMatchingTabAndWaitsForClose() throws {
        let (state, initial, load) = try isolatedWorkspace()
        let root = FileManager.default.homeDirectoryForCurrentUser
        let fine = root.appendingPathComponent("bin/fine")
        let wrapper = URL(fileURLWithPath: SessionLayer.executable)
        try XCTSkipIf(FileManager.default.fileExists(atPath: fine.path) || wrapper.path.hasPrefix(root.path + "/") == false,
                      "requires a fresh isolated home")
        let original = try Data(contentsOf: wrapper)
        let script = try XCTUnwrap(String(data: original, encoding: .utf8))
        try XCTSkipUnless(script.contains("layout-test-peer-state"), "requires the test session CLI")
        try FileManager.default.createDirectory(at: fine.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fine) }
        func stub(_ session: String) throws {
            try """
            #!/bin/sh
            [ "$*" = "attach qa@arch --json" ] || exit 1
            echo '{"id":"0020ECFA-B84E-49A7-9C26-B4D6BD46AA11","smSession":"\(session)","harness":"freehand"}'
            """.write(to: fine, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fine.path)
        }
        _ = try SessionLayer.runSync(["tab", "new", "--ws", initial.workspace, "--json"]).get()
        let pane = try XCTUnwrap(initial.currentTab?.focus)
        _ = try SessionLayer.runSync(["bind", pane, "qa@arch", "--ws", initial.workspace, "--json"]).get()
        let layout = try load()
        let key = LayoutDirectory.key(workspace: layout.workspace, host: layout.host)
        LayoutDirectory.shared.reloadLocal()
        try until { LayoutDirectory.shared.layouts[key] == layout }
        func move() throws -> String? {
            var done = false, message: String?
            state.moveLayoutPaneToFine(pane, in: layout) { message = $0; done = true }
            var duplicate: String?
            state.moveLayoutPaneToFine(pane, in: layout) { duplicate = $0 }
            XCTAssertNotNil(duplicate)
            try until { done }
            return message
        }
        try stub("qa@mac")
        XCTAssertTrue(try XCTUnwrap(move()).contains("엔진"))
        XCTAssertEqual(try load(), layout)
        try stub("qa@arch")
        try Data("#!/bin/sh\necho refused >&2\nexit 18\n".utf8).write(to: wrapper)
        XCTAssertTrue(try XCTUnwrap(move()).contains("refused"))
        XCTAssertEqual(try load(), layout)
        try original.write(to: wrapper)
        XCTAssertNil(try move())
        XCTAssertNil(try load().panes[pane])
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
        var cli = repo.appendingPathComponent("bin/sm-session")
        let peer = repo.appendingPathComponent("peer/bin")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: cli.path)
                          && FileManager.default.fileExists(atPath: peer.appendingPathComponent("peer_core.py").path),
                          "requires the session CLI and peer checkout")
        let wrapper = URL(fileURLWithPath: SessionLayer.executable)
        let ownsWrapper = !FileManager.default.fileExists(atPath: wrapper.path)
        if ownsWrapper {
            if ProcessInfo.processInfo.environment["SM_SHELL_IO"] == "1" {
                // The shell attach code resolves peer-hold beside sm_session.py.
                // Mirror that install layout inside the disposable test home.
                let bin = home.appendingPathComponent("test-bin")
                let holder = repo.appendingPathComponent("hold/target/release/peer-hold")
                try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: holder.path), "build peer-hold first")
                if !FileManager.default.fileExists(atPath: bin.path) {
                    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                    for file in ["sm-session", "sm_session.py", "sm_layout.py", "sm_usage.py"] {
                        try FileManager.default.copyItem(at: repo.appendingPathComponent("bin/" + file),
                                                         to: bin.appendingPathComponent(file))
                    }
                    try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("peer-hold"),
                                                               withDestinationURL: holder)
                }
                cli = bin.appendingPathComponent("sm-session")
            }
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
