import XCTest
@testable import SpaceManager

final class WorkspaceLayoutTests: XCTestCase {
    /// 세션 층이 실제로 쓰는 모양(10/31 saengjon.json을 줄였다).
    private let sample = """
    {"schema": 1, "workspace": "saengjon", "host": "mac", "cwd": "/w", "version": 4, "active_tab": "t-2",
     "tabs": [{"id": "t-1", "name": "lead", "focus": "p-1", "zoom": null, "root": {"pane": "p-1"}},
              {"id": "t-2", "name": "workers", "focus": "p-3", "zoom": null,
               "root": {"dir": "row", "children": [{"pane": "p-2", "size": 0.5},
                        {"dir": "col", "size": 0.5, "children": [{"pane": "p-3", "size": 0.25}, {"pane": "p-4", "size": 0.75}]}]}}],
     "panes": {"p-1": {"session": "inche-lead", "shell": false, "tmux_pane": "%4"},
               "p-2": {"session": "inche-script", "shell": false}, "p-3": {"session": null, "shell": true},
               "p-4": {"session": "inche-video"}},
     "adopted_from": "tmux:saengjon"}
    """

    func testDecodesTheSessionLayerFile() throws {
        let layout = try WorkspaceLayout.decode(Data(sample.utf8))
        XCTAssertEqual(layout.version, 4)
        XCTAssertEqual(layout.currentTab?.name, "workers")
        XCTAssertEqual(layout.currentTab?.root.paneIDs, ["p-2", "p-3", "p-4"])
        XCTAssertEqual(layout.panes["p-1"]?.tmuxPane, "%4")
        XCTAssertEqual(layout.panes["p-3"]?.shell, true)
        XCTAssertEqual(layout.panes["p-4"]?.shell, false, "세션이 있으면 셸이 아니다")
        XCTAssertEqual(layout.tab(containing: "p-1")?.id, "t-1")
    }

    func testFramesFollowSizesWithGaps() throws {
        let root = try XCTUnwrap(WorkspaceLayout.decode(Data(sample.utf8)).currentTab?.root)
        let frames = root.frames(in: CGRect(x: 0, y: 0, width: 208, height: 108), gap: 8)
        XCTAssertEqual(frames["p-2"], CGRect(x: 0, y: 0, width: 100, height: 108))
        XCTAssertEqual(frames["p-3"], CGRect(x: 108, y: 0, width: 100, height: 25))
        XCTAssertEqual(frames["p-4"], CGRect(x: 108, y: 33, width: 100, height: 75))
    }

    /// 경계선을 끌면 그 선 양쪽 두 칸만 바뀌고, 둘 다 너무 얇아지지 않는다(세션 층의 --toward와 같다).
    func testBoundaryDragChangesOnlyTheTwoNeighbours() {
        let row = LayoutNode.split(dir: .row, children: [.pane(id: "a", size: 0.25), .pane(id: "b", size: 0.25), .pane(id: "c", size: 0.5)], size: 1)
        let rect = CGRect(x: 0, y: 0, width: 416, height: 100)
        let boundaries = row.boundaries(in: rect, gap: 8)
        XCTAssertEqual(boundaries.count, 2)
        let between = boundaries[0]
        XCTAssertEqual(between.leadingPane, "a")
        let sizes = between.sizes(at: CGPoint(x: 154, y: 50), gap: 8)
        XCTAssertEqual(sizes[0], 0.375, accuracy: 0.001)
        XCTAssertEqual(sizes[1], 0.125, accuracy: 0.001)
        XCTAssertEqual(sizes[2], 0.5)
        let squeezed = between.sizes(at: CGPoint(x: 400, y: 50), gap: 8)
        XCTAssertEqual(squeezed[1], 0.05, accuracy: 0.001)
    }

    /// 명령에 넘길 패널은 그 경계의 줄에 바로 닿아야 한다 — 같은 방향 가지 안이면 다른 줄을 바꾼다.
    func testResizeTargetSkipsNestedSameDirectionBranches() {
        let nestedRow = LayoutNode.split(dir: .row, children: [.pane(id: "x", size: 0.5), .pane(id: "y", size: 0.5)], size: 0.5)
        XCTAssertNil(nestedRow.resizeTarget(crossing: .row))
        let column = LayoutNode.split(dir: .col, children: [nestedRow, .pane(id: "z", size: 0.5)], size: 0.5)
        XCTAssertEqual(column.resizeTarget(crossing: .row), "z")
        XCTAssertEqual(LayoutNode.pane(id: "p", size: 1).resizeTarget(crossing: .col), "p")
    }

    /// 고르는 상자 자리: 같은 방향 줄이면 그 줄에 끼우고, 아니면 그 잎을 둘로 나눈다.
    func testPaneNamingAnotherMachineAttachesThere() {
        let here = WorkspaceLayout.Pane(session: "w1")
        XCTAssertEqual(here.agent(layoutHost: "mac")?.name, "w1")
        XCTAssertEqual(here.agent(layoutHost: "mac")?.host, "mac")
        // sm split --attach fb-front@arch 로 맥 워크스페이스에 넣은 칸
        let there = WorkspaceLayout.Pane(session: "fb-front@arch")
        XCTAssertEqual(there.agent(layoutHost: "mac")?.name, "fb-front")
        XCTAssertEqual(there.agent(layoutHost: "mac")?.host, "arch")
        XCTAssertNil(WorkspaceLayout.Pane(session: nil, shell: true).agent(layoutHost: "mac"))
    }

    /// 끌어 온 패널을 다른 패널의 한쪽에 붙이기. 세션 층(`sm move --beside`, tests/test_sm_layout.py)과 같은 경우·같은 답.
    func testDockingAPaneBesideAnotherMatchesTheSessionLayer() {
        func row(_ kids: [(String, Double)]) -> LayoutNode {
            .split(dir: .row, children: kids.map { .pane(id: $0.0, size: $0.1) }, size: 1)
        }
        func leaves(_ node: LayoutNode) -> [String: CGRect] { node.frames(in: CGRect(x: 0, y: 0, width: 1000, height: 1000), gap: 0) }
        func assertSameFrames(_ a: LayoutNode, _ b: LayoutNode, file: StaticString = #filePath, line: UInt = #line) {
            let fa = leaves(a), fb = leaves(b)
            XCTAssertEqual(Set(fa.keys), Set(fb.keys), file: file, line: line)
            for (id, frame) in fa {
                guard let other = fb[id] else { continue }
                XCTAssertEqual(frame.minX, other.minX, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.minY, other.minY, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.width, other.width, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.height, other.height, accuracy: 1, file: file, line: line)
            }
        }
        let abc = row([("A", 0.5), ("B", 0.25), ("C", 0.25)])
        // 1. A를 B 오른쪽으로 → B · A · C
        assertSameFrames(abc.docking("A", beside: "B", side: .right), row([("B", 0.25), ("A", 0.25), ("C", 0.5)]))
        // 2. C를 A 아래로 → (A / C) · B
        assertSameFrames(abc.docking("C", beside: "A", side: .down),
                         .split(dir: .row, children: [.split(dir: .col, children: [.pane(id: "A", size: 0.5), .pane(id: "C", size: 0.5)],
                                                             size: 0.666667),
                                                      .pane(id: "B", size: 0.333333)], size: 1))
        // 3. C를 A 왼쪽으로 → C · A · B
        let abc2 = row([("A", 0.25), ("B", 0.25), ("C", 0.5)])
        assertSameFrames(abc2.docking("C", beside: "A", side: .left), row([("C", 0.25), ("A", 0.25), ("B", 0.5)]))
        // 6. 이미 그 자리이거나 자기 자신: 모양이 같아 명령을 보내지 않는다
        XCTAssertTrue(abc2.docking("B", beside: "A", side: .right).sameArrangement(as: abc2))
        XCTAssertEqual(abc2.docking("A", beside: "A", side: .left), abc2)
        XCTAssertFalse(abc.docking("A", beside: "B", side: .right).sameArrangement(as: abc))
        // 마지막 패널은 뺄 수 없다
        XCTAssertNil(LayoutNode.pane(id: "A", size: 1).removing("A"))
    }

    /// 손이 놓인 자리 → 붙일 쪽. 가장자리 30% 안이면 가까운 쪽, 가운데면 자리 바꾸기(nil).
    func testDropSideFollowsTheNearestEdge() {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 200)
        XCTAssertEqual(PaneSide.at(CGPoint(x: 120, y: 200), in: frame), .left)
        XCTAssertEqual(PaneSide.at(CGPoint(x: 480, y: 200), in: frame), .right)
        XCTAssertEqual(PaneSide.at(CGPoint(x: 300, y: 110), in: frame), .up)
        XCTAssertEqual(PaneSide.at(CGPoint(x: 300, y: 290), in: frame), .down)
        XCTAssertNil(PaneSide.at(CGPoint(x: 300, y: 200), in: frame))
    }

    func testPendingPaneIsInsertedBesideTheFocusedPane() {
        let row = LayoutNode.split(dir: .row, children: [.pane(id: "a", size: 0.5), .pane(id: "b", size: 0.5)], size: 1)
        XCTAssertEqual(row.inserting("n", beside: "a", dir: .row).paneIDs, ["a", "n", "b"])
        guard case .split(.row, let children, _) = row.inserting("n", beside: "a", dir: .row) else { return XCTFail() }
        XCTAssertEqual(children.map(\.size), [0.25, 0.25, 0.5])
        let down = row.inserting("n", beside: "b", dir: .col)
        XCTAssertEqual(down.paneIDs, ["a", "b", "n"])
        guard case .split(.row, let outer, _) = down, case .split(.col, _, let size) = outer[1] else { return XCTFail() }
        XCTAssertEqual(size, 0.5)
    }
}
