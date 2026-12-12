import Foundation

/// `sm reveal NAME@HOST`: Fine 노치의 알림을 누르면 Fine이 이것을 부른다(10/31, harness-w1-2와 정한 길).
/// SEOL이 노치에서 "나를 필요로 하는" 에이전트를 누르면, 그 에이전트가 보이는 패널이 앞에 나와 바로 답할 수 있다.
extension AppState {
    /// 이 창에서 그 워크스페이스를 고르고, 그 세션이 보이는 패널로 포커스와 키를 옮긴다. 어느 패널에도 없으면
    /// 새 탭에 붙인다. 원격 배치는 고른 뒤에야 따라오기 시작하므로, 배치가 들어올 때까지 잠깐 기다린다.
    func reveal(session target: RevealTarget, in workspace: Workspace, layoutKey key: String, pane hint: String?,
                focus wantsFocus: Bool = true,
                completion: @escaping (Result<(tab: String, pane: String), SessionLayer.Failure>) -> Void) {
        if selectedWorkspace?.id != workspace.id { selectWorkspace(workspace) }
        let deadline = Date().addingTimeInterval(8)
        var openedTab = false
        // 앱이 아는 배치는 파일 감시로 따라오므로 방금 바뀐 것을 아직 모를 수 있다. 처음 못 찾으면 다시 읽고 한 번 더
        // 본 뒤에야 새 탭을 연다 — 바로 열면 세션 층이 "이미 보인다"며 거절했고, 그게 그대로 실패로 돌아갔다
        // (11/21: 방금 붙인 칸을 sm show가 못 찾음).
        var reloaded = false
        var finished = false
        func finish(_ result: Result<(tab: String, pane: String), SessionLayer.Failure>) {
            guard !finished else { return }
            finished = true
            completion(result)
        }
        func attempt() {
            guard !finished else { return }
            guard selectedWorkspace?.id == workspace.id else {
                finish(.failure(.init(message: "The selected workspace changed before reveal finished.")))
                return
            }
            if let layout = LayoutDirectory.shared.layouts[key] {
                if let pane = target.pane(in: layout, hint: hint), let tab = layout.tab(containing: pane) {
                    focusLayoutPane(pane, in: layout)
                    // Agent requests select the pane inside sm without requesting keyboard focus.
                    if wantsFocus {
                        let terminal = layoutTerminals.session(for: pane, in: layout, workspace: workspace)
                        terminal.focusTerminal {
                            guard let current = LayoutDirectory.shared.layouts[key],
                                  target.pane(in: current, hint: pane) == pane else { return false }
                            return self.mayFocusLayoutTab(tab.id, workspaceID: workspace.id, layoutKey: key, pane: pane)
                        }
                    }
                    finish(.success((tab.id, pane)))
                    return
                }
                if !reloaded {
                    reloaded = true
                    LayoutDirectory.shared.reloadLocal { attempt() }
                    return
                }
                if !openedTab {
                    openedTab = true
                    let address = target.attachment(on: layout.host)
                    runLayoutCommand(["tab", "new", "--focus", "--attach", address], layout: layout) { result in
                        // "이미 보인다": 세션 층에는 그 칸이 있다 — 앱의 배치가 따라오면 아래에서 찾는다.
                        if case .failure(let failure) = result, !failure.message.contains("already shown") {
                            finish(.failure(failure))
                        }
                        // 성공이면 배치 파일(원격은 watch)이 곧 새 탭을 가져온다 — 아래에서 다시 찾는다.
                    }
                }
            }
            guard Date() < deadline else {
                finish(.failure(.init(message: "\(key)의 배치에서 \(target.name)@\(target.host) 패널을 찾지 못했습니다")))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: attempt)
        }
        attempt()
    }

    /// 사이드바 활동 목록이나 퀵 스위처(⌘K)에서 에이전트를 눌렀을 때, 이 창이 가진 워크스페이스 중
    /// 해당 에이전트가 속한 곳을 찾아 패널로 바로 이동한다.
    @discardableResult
    func revealPeerAgent(_ agent: PeerAgent) -> Bool {
        let target = RevealTarget(name: agent.name, host: agent.host)
        // 1) 이미 배치의 어느 패널에 올라가 있는 경우
        for workspace in workspaces {
            let key = layoutKey(for: workspace)
            if let layout = LayoutDirectory.shared.layouts[key],
               let pane = target.pane(in: layout) {
                reveal(session: target, in: workspace, layoutKey: key, pane: pane) { _ in }
                return true
            }
        }
        // 2) 배치에 아직 안 올라갔거나 원격 배치를 아직 안 열었을 때: 호스트 + 작업 경로로 워크스페이스 추정
        let localHost = PeerDirectory.shared.localHostName
        let matched = workspaces.first { workspace in
            let wsHost = sessionHost(for: workspace) ?? localHost
            guard wsHost == agent.host else { return false }
            if let cwd = agent.cwd, !cwd.isEmpty {
                let wsPath = workspace.isRemote ? workspace.remoteDirectoryPath : workspace.rootPath
                let normalizedCwd = (cwd as NSString).standardizingPath
                let normalizedWs = (wsPath as NSString).standardizingPath
                if normalizedCwd == normalizedWs || normalizedCwd.hasPrefix(normalizedWs + "/") {
                    return true
                }
            }
            return agent.name.lowercased().hasPrefix(workspace.effectiveLayoutName.lowercased() + "-")
        }
        if let workspace = matched {
            let key = layoutKey(for: workspace)
            reveal(session: target, in: workspace, layoutKey: key, pane: nil) { _ in }
            return true
        }
        return false
    }
}
