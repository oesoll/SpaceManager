import AppKit

/// 세션을 화면에서 떼는 것과, 이 자리에서만 사는 셸을 끝내는 것은 다르다.
enum LayoutClose: Equatable {
    case pane(String), tab(String)

    var title: String {
        switch self { case .pane: "패널 닫기"; case .tab: "탭 닫기" }
    }

    struct Contents: Equatable {
        let ids: [String]
        let shells: Set<String>
    }

    func contents(in layout: WorkspaceLayout) -> Contents? {
        let ids: [String]
        switch self {
        case .pane(let pane):
            guard let tab = layout.tab(containing: pane), tab.root.paneIDs.count > 1 else { return nil }
            ids = [pane]
        case .tab(let id):
            guard layout.tabs.count > 1, let tab = layout.tabs.first(where: { $0.id == id }) else { return nil }
            ids = tab.root.paneIDs
        }
        let shells = Set(ids.filter { layout.panes[$0]?.session == nil })
        return Contents(ids: ids, shells: shells)
    }
}

extension AppState {
    func requestLayoutClose(_ action: LayoutClose, in layout: WorkspaceLayout) {
        guard !hasClosed, let workspace = selectedWorkspace, layoutInteraction.draft == nil,
              let contents = action.contents(in: layout) else { return }
        let key = layoutKey(for: workspace)
        guard key == LayoutDirectory.key(workspace: layout.workspace, host: layout.host) else { return }
        let confirm = { [weak self] in
            // 확인을 읽던 사이 다른 사람이 패널을 붙였다면 새 구성으로 다시 요청해야 한다.
            guard let self, !self.hasClosed, self.selectedWorkspace?.id == workspace.id, self.layoutInteraction.draft == nil,
                  let current = LayoutDirectory.shared.layouts[key], action.contents(in: current) == contents else { return }
            switch action {
            case .pane(let id): self.closeLayoutPane(id, in: current)
            case .tab(let id): self.closeLayoutTab(id, in: current)
            }
        }
        guard !contents.shells.isEmpty else { confirm(); return }
        guard let window = WorkspaceWindowRegistry.shared.liveEntries().first(where: { $0.state === self })?.window,
              window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "셸 \(contents.shells.count)개를 종료할까요?"
        alert.informativeText = "셸에서 실행 중인 작업이 중단될 수 있습니다."
            + (contents.ids.count > contents.shells.count ? " 에이전트 세션은 뒤에서 계속 실행됩니다." : "")
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: action.title).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { confirm() } }
    }
}
