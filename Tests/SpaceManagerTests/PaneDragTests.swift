import AppKit
import Testing
import Observation
import os
@testable import SpaceManager

@MainActor
struct PaneDragTests {
    private let layout = WorkspaceLayout(workspace: "lab", host: "mac", cwd: "/work", version: 1, activeTab: "main",
        tabs: [
            .init(id: "main", name: "main", focus: "a", zoom: nil, root: .split(dir: .row, children: [
                .pane(id: "a", size: 0.5), .pane(id: "b", size: 0.5)
            ], size: 1)),
            .init(id: "test", name: "qa", focus: "c", zoom: nil, root: .pane(id: "c", size: 1))
        ], panes: ["a": .init(session: "a"), "b": .init(session: "b"), "c": .init(session: "c")])

    @Test func dropOnPaneTabAndEmptySpace() throws {
        let tab = try #require(layout.currentTab)
        let drag = PaneDragSession()
        drag.area = CGRect(x: 200, y: 8, width: 808, height: 500)
        drag.notch = BottomNotch(left: 260, right: 50)
        drag.chips = [
            PaneDropGeometry.strip: CGRect(x: 204, y: 490, width: 140, height: 22),
            "main": CGRect(x: 204, y: 490, width: 60, height: 22),
            "test": CGRect(x: 268, y: 490, width: 100, height: 22),
            PaneDropGeometry.newTab: CGRect(x: 400, y: 490, width: 24, height: 22)
        ]
        func update(_ x: CGFloat, _ y: CGFloat) {
            drag.update(at: CGPoint(x: x, y: y), moving: "a", in: layout, tab: tab, root: tab.root)
        }
        update(811, 210)
        #expect(drag.target == .swap("b"))
        update(811, 25)
        #expect(drag.target == .split("b", .up))
        #expect(drag.preview?.frame == CGRect(x: 200, y: 8, width: 808, height: 246))
        update(410, 501)
        #expect(drag.target == .newTab)
        update(286, 499)
        #expect(drag.target == .tab("test"))
        #expect(drag.preview?.frame.maxX == 344)
        update(354, 499)
        #expect(drag.target == nil)
        update(230, 499)
        #expect(drag.target == nil)
        update(606, 260)
        #expect(drag.target == nil)
        update(198, 0)
        #expect(drag.finish(in: layout, tab: tab) == nil)
        #expect(drag.preview == nil)
        #expect(!drag.isDragging)
    }

    @Test func repeatedDragTracksResizeAndExcludesTheTabNotch() throws {
        let tab = try #require(layout.currentTab)
        let drag = PaneDragSession()
        drag.area = CGRect(x: 200, y: 8, width: 808, height: 500)
        let point = CGPoint(x: 811, y: 25)
        for _ in 0..<100 {
            drag.update(at: point, moving: "a", in: layout, tab: tab, root: tab.root)
        }
        #expect(drag.preview?.frame.width == 808)
        drag.area.size.width = 900
        drag.update(at: point, moving: "a", in: layout, tab: tab, root: tab.root)
        #expect(drag.preview?.frame.width == 900)
        drag.notch = BottomNotch(left: 220, right: 40)
        drag.update(at: CGPoint(x: 1080, y: 500), moving: "a", in: layout, tab: tab, root: tab.root)
        #expect(drag.preview == nil)
        drag.update(at: CGPoint(x: 225, y: 500), moving: nil, in: layout, tab: tab, root: tab.root)
        #expect(drag.preview == nil)
    }

    @Test func creationDoesNotSwapAndCancellationDoesNotCommit() throws {
        let tab = try #require(layout.currentTab)
        let drag = PaneDragSession()
        drag.area = CGRect(x: 200, y: 8, width: 808, height: 500)
        drag.update(at: CGPoint(x: 402, y: 255), moving: nil, in: layout, tab: tab, root: tab.root)
        guard case .split("a", _) = drag.target else { Issue.record("New pane would replace an existing pane"); return }
        drag.clear()
        #expect(drag.finish(in: layout, tab: tab) == nil)
        drag.update(at: CGPoint(x: 402, y: 255), moving: nil, in: layout, tab: tab, root: tab.root)
        #expect(drag.finish(in: layout, tab: layout.tabs[1]) == nil)
    }

    @Test func pollingBackoffOnlyWithLiveFileWatch() {
        #expect(PeerDirectory.snapshotDelay(active: true, lastRun: 0, quietReads: 4, watching: false, remote: true) == 2)
        #expect(PeerDirectory.snapshotDelay(active: true, lastRun: 0, quietReads: 4, watching: true, remote: true) == 4)
        #expect(PeerDirectory.snapshotDelay(active: true, lastRun: 0, quietReads: 4, watching: true, remote: false) == 8)
        #expect(PeerDirectory.snapshotDelay(active: false, lastRun: 4, quietReads: 4, watching: true, remote: true) == 20)
    }

    @Test func waitingShortcutCyclesAcrossTabsAndSkipsStaleRows() {
        let directory = PeerDirectory(command: [], localHost: "mac")
        func agent(_ name: String, _ state: PeerState, _ since: Double) -> PeerAgent {
            PeerAgent(id: name, name: name, host: "mac", target: "sm:" + name, state: state,
                      since: Date(timeIntervalSince1970: since))
        }
        let a = agent("a", .blocked, 60), b = agent("b", .error, 5)
        var c = agent("c", .blocked, 30)
        func next(_ pane: String?) -> String? {
            AppState.nextWaitingPane(in: layout, after: pane, directory: directory)
        }
        #expect(next(nil) == nil)
        directory.apply(PeerListing(peers: [a, b, c]))
        #expect(next(nil) == "c")
        #expect(next("c") == "a")
        #expect(next("a") == "b")
        #expect(next("b") == "c")
        c.isStale = true
        directory.apply(PeerListing(peers: [a, b, c]))
        #expect(next("b") == "a")
    }

    @Test func unrelatedPeerDoesNotInvalidatePane() {
        let directory = PeerDirectory(command: [], localHost: "mac")
        let start = Date()
        func agent(_ name: String, _ state: PeerState) -> PeerAgent {
            PeerAgent(id: name, name: name, host: "mac", target: "sm:" + name, state: state, since: start)
        }
        directory.apply(PeerListing(peers: [agent("a", .idle), agent("b", .idle)]))
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = directory.paneAgent(name: "a", host: "mac")
        } onChange: { changed.withLock { $0 = true } }
        directory.apply(PeerListing(peers: [agent("b", .working), agent("a", .idle)]))
        #expect(!changed.withLock { $0 })
        directory.apply(PeerListing(peers: [agent("a", .working), agent("b", .working)]))
        #expect(changed.withLock { $0 })
    }
}
