import XCTest
@testable import SpaceManager

final class RevealTargetTests: XCTestCase {
    private let target = RevealTarget(name: "qa", host: "arch")

    private func layout(_ workspace: String, _ host: String, _ sessions: [String]) -> WorkspaceLayout {
        var panes: [String: WorkspaceLayout.Pane] = [:]
        let tabs = sessions.enumerated().map { index, session -> WorkspaceLayout.Tab in
            let id = "p\(index)"
            panes[id] = .init(session: session)
            return .init(id: "t\(index)", name: session, focus: id, zoom: nil, root: .pane(id: id, size: 1))
        }
        return WorkspaceLayout(workspace: workspace, host: host, cwd: "/", version: 1,
                               activeTab: tabs.first?.id, tabs: tabs, panes: panes)
    }

    func testFineReceiptMatchesBothAddressAndHarness() {
        let row = Data(#"{"id":"9D091AD8-AA39-458F-95C2-8F6D44D7C1D1","smSession":"qa@arch","harness":"codex"}"#.utf8)
        XCTAssertTrue(FineControl.confirmsTab(row, target: "qa@arch", harness: "codex"))
        XCTAssertTrue(FineControl.confirmsTab(row, target: "qa@arch", harness: nil))
        XCTAssertFalse(FineControl.confirmsTab(row, target: "qa", harness: nil))
        XCTAssertFalse(FineControl.confirmsTab(row, target: "qa@arch", harness: "claude"))
        XCTAssertFalse(FineControl.confirmsTab(Data("{}".utf8), target: "qa@arch", harness: nil))
    }

    func testHomonymsPreferCrossHostPaneForSMAndFine() {
        let layouts = ["B@mac": layout("B", "mac", ["qa@mac", "QA@arch"])]
        for parent in [nil, "fine-parent"] {
            let route = target.route(ownerWorkspace: "A", ownerPane: nil, layouts: layouts, fineTab: parent)
            XCTAssertEqual(route, .sm(.init(workspace: "B", host: "mac", pane: "p1")))
        }
    }

    func testStaleOwnerPaneLosesToMatchingLayout() {
        let layouts = ["A@arch": layout("A", "arch", ["other"]),
                       "B@mac": layout("B", "mac", ["qa@arch"])]
        XCTAssertEqual(target.route(ownerWorkspace: "A", ownerPane: "p0", layouts: layouts, fineTab: "parent"),
                       .sm(.init(workspace: "B", host: "mac", pane: "p0")))
    }

    func testReusedHintAndNewAttachmentRequireTargetHost() {
        let before = layout("B", "mac", ["qa@arch"])
        let reused = layout("B", "mac", ["qa"])
        let attached = layout("B", "mac", ["qa", target.attachment(on: "mac")])
        let hint = target.pane(in: before)
        XCTAssertEqual(hint, "p0")
        XCTAssertNil(target.pane(in: reused, hint: hint))
        XCTAssertEqual(target.attachment(on: "mac"), "qa@arch")
        XCTAssertEqual(target.attachment(on: "arch"), "qa")
        XCTAssertEqual(target.pane(in: attached, hint: hint), "p1")
    }

    func testOwnerPaneWinsWhenAlsoShownElsewhere() {
        let layouts = ["A@arch": layout("A", "arch", ["qa"]),
                       "B@mac": layout("B", "mac", ["qa@arch"])]
        XCTAssertEqual(target.route(ownerWorkspace: "A", ownerPane: "p0", layouts: layouts, fineTab: nil),
                       .sm(.init(workspace: "A", host: "arch", pane: "p0")))
    }

    func testUnloadedOwnerPaneWaitsForValidationInSM() {
        let route = target.route(ownerWorkspace: "A", ownerPane: "p0", layouts: [:], fineTab: "parent")
        XCTAssertEqual(route, .sm(.init(workspace: "A", host: "arch", pane: "p0")))
    }

    func testFineKeepsInferredOwnerAsFallback() {
        let layouts = ["B@mac": layout("B", "mac", ["qa"])]
        let owner = RevealTarget.Placement(workspace: "A", host: "arch", pane: nil)
        XCTAssertEqual(target.route(ownerWorkspace: "A", ownerPane: nil, layouts: layouts, fineTab: "parent"),
                       .fine(parent: "parent", fallback: owner))
        XCTAssertEqual(target.route(ownerWorkspace: "A", ownerPane: nil, layouts: layouts, fineTab: nil), .sm(owner))
    }
}
