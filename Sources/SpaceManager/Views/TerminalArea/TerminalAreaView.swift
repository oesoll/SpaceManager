import SwiftUI

/// 탭과 터미널의 위치만 바꾼다. 오른쪽 아래 에이전트 노치와 미리보기는 양쪽 배치에서 같다.
struct TerminalAreaView: View {
    let style: WindowLayoutStyle
    let isCompact: Bool
    @EnvironmentObject var appState: AppState
    @ObservedObject private var layouts = LayoutDirectory.shared
    @ObservedObject private var peers = PeerDirectory.shared
    @StateObject private var preview = AgentPreview()
    @State private var notch = BottomNotch.none
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 노치 안쪽 여백. 왼쪽은 칩이 카드 세로줄에 가깝게, 오른쪽은 노치 곡선에서 숨 쉴 만큼.
    static let leadingInset: CGFloat = 4
    static let trailingInset: CGFloat = 10

    private var layoutKey: String? {
        appState.selectedWorkspace.map { appState.layoutKey(for: $0) }
    }

    /// 이 워크스페이스에서 돌지만 sm 패널에는 없는 에이전트.
    private var shelfAgents: [ShelfAgent] {
        guard let key = layoutKey, let layout = layouts.layouts[key] else { return [] }
        return ShelfAgent.from(layout: layout, layouts: Array(layouts.layouts.values), peers: peers)
    }

    /// 노치 폭, 칩과 묶음이 바뀌는 움직임. 위 화면의 탭·워크스페이스 전환과 같은 스프링이라 한 몸으로 움직인다.
    private var resize: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1.0)
    }

    /// 워크스페이스가 바뀔 때 칩이 들어오는 쪽: 위 화면처럼 사이드바에서 아래면 아래에서, 위면 위에서.
    @State private var lastWorkspaceIndex = 0
    private var workspaceIndex: Int {
        appState.workspaces.firstIndex { $0.id == appState.selectedWorkspace?.id } ?? 0
    }
    private var chipsEnter: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let dy: CGFloat = workspaceIndex >= lastWorkspaceIndex ? 8 : -8
        return .asymmetric(insertion: .offset(y: dy).combined(with: .opacity),
                           removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
    /// 처음 잰 폭은 움직이지 않고 바로 둔다(창이 뜰 때 노치가 자라나지 않게).
    @State private var measured = (left: false, right: false)

    var body: some View {
        let agents = shelfAgents
        let top = style == .top
        let header = style.tabRowHeight
        let cuts = top ? BottomNotch(right: notch.right) : notch
        // 접힌 사이드바보다 넓은 신호등과 탭 사이에 8pt씩 두 칸을 비운다.
        let leading = top ? (isCompact ? 3 * ContentView.cardGap : 0) : Self.leadingInset
        return GeometryReader { proxy in
            let size = proxy.size
            let tabWidth = max(120, size.width - (top ? leading + 60 : notch.right + 160))
            let band = BottomNotch.height + ContentView.cardGap
            ZStack(alignment: .topLeading) {
                // 카드 바탕·테두리는 TabSurfaceView가 그린다 — 탭을 나누면 카드가 여럿이 된다. 카드는 노치 자리를 파낸다.
                TabSurfaceView()
                    .environment(\.bottomNotch, cuts)
                    .frame(width: size.width, height: max(0, size.height - header))
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        appState.layoutInteraction.paneDrag.area = frame
                    }
                    .padding(.top, header)

                // 노치 자리를 바탕색으로 한 번 더 덮는다 — 터미널 표면(AppKit)이 클립 밖에 그리거나 그 자리의 클릭을
                // 받지 않게. 모양 안만 클릭을 받는다.
                ZStack {
                    NotchFillShape(side: .left, width: cuts.left, below: ContentView.cardGap)
                    NotchFillShape(side: .right, width: notch.right, below: ContentView.cardGap)
                }
                .foregroundStyle(Color(Chrome.canvas))
                .frame(width: size.width, height: size.height + ContentView.cardGap)

                // 같은 칩을 옮겨 스크롤 위치와 패널을 끌어 놓을 탭의 좌표를 유지한다.
                HStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        TabStripBar(layouts: .shared, peers: .shared, interaction: appState.layoutInteraction,
                                    maxWidth: tabWidth)
                            .padding(.leading, leading)
                            .padding(.trailing, top ? 0 : Self.trailingInset)
                            .frame(height: top ? header : band)
                            .fixedSize(horizontal: true, vertical: false)
                            .onGeometryChange(for: CGFloat.self) { top ? 0 : $0.size.width } action: { width in
                                let next = appState.selectedLayout == nil ? 0 : width
                                guard next != notch.left else { return }
                                if !top && (measured.left || next == 0) {
                                    withAnimation(resize) { notch.left = next }
                                } else {
                                    notch.left = next
                                }
                                measured.left = next > 0
                            }
                            .id(layoutKey ?? "")
                            .transition(chipsEnter)
                    }
                    .animation(resize ?? .easeOut(duration: 0.15), value: layoutKey)
                    if top {
                        WindowDragSurface()
                            .frame(minWidth: 48, maxWidth: .infinity)
                    }
                }
                .frame(height: top ? header : band)
                .offset(y: top ? 0 : size.height - BottomNotch.height)

                // 오른쪽 노치: 화면 밖 에이전트 묶음. 없으면 노치도 없다.
                // 생길 때는 노치가 오른쪽 끝에서 열리며 로고가 따라 나오고, 사라질 때는 로고가 먼저 흐려진 뒤 노치가 닫힌다.
                ZStack(alignment: .trailing) {
                    if !agents.isEmpty {
                        AgentShelf(agents: agents) { agent in openPreview(agent) }
                            .fixedSize()
                            .frame(height: band)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                                guard width != notch.right else { return }
                                withAnimation(resize) { notch.right = width }
                            }
                            // 워크스페이스를 바꿀 때는 새 묶음이 먼저 폭을 잴 수 있다 — 정말 비었을 때만 닫는다.
                            .onDisappear { if shelfAgents.isEmpty { withAnimation(resize) { notch.right = 0 } } }
                            .id(layoutKey ?? "")
                            .transition(reduceMotion ? .opacity
                                        : .asymmetric(insertion: .offset(x: 10).combined(with: .opacity),
                                                      removal: .opacity.animation(.easeOut(duration: 0.1))))
                    }
                }
                .frame(width: size.width, height: band, alignment: .trailing)
                .animation(resize ?? .easeOut(duration: 0.15), value: agents.isEmpty)
                .animation(resize ?? .easeOut(duration: 0.15), value: layoutKey)
                .offset(y: size.height - BottomNotch.height)

                // 미리보기: 오른쪽 노치 위에 뜬다(노치가 원점 — 닫으면 그리로 돌아간다).
                if let agent = preview.agent, let session = preview.session {
                    let width = min(860, max(420, size.width * 0.62))
                    let height = min(600, max(280, size.height * 0.62))
                    AgentPreviewCard(agent: agent, session: session,
                                     attention: agents.first { $0.id == agent.id }?.attention ?? agent.attention,
                                     onOpenInPane: { openInPane(agent) },
                                     onOpenInTab: { openInTab(agent) },
                                     onClose: closePreview)
                        .frame(width: width, height: height)
                        .offset(x: size.width - width - 4, y: size.height - BottomNotch.height - height - 8)
                        .transition(reduceMotion ? .opacity
                                    : .scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity))
                        .zIndex(5)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .overlay {
                PaneDropOverlay(session: appState.layoutInteraction.paneDrag)
                    .padding(.top, header)
            }
            .onPreferenceChange(PaneDropGeometry.self) { appState.layoutInteraction.paneDrag.chips = $0 }
            .onChange(of: cuts, initial: true) { _, value in appState.layoutInteraction.paneDrag.notch = value }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 1.0),
                       value: preview.agent?.id)
        }
        .onChange(of: style, initial: true) { _, _ in
            appState.layoutInteraction.windowLayoutChanged(pointer: NSEvent.mouseLocation)
        }
        .onChange(of: layoutKey) { _, _ in appState.layoutInteraction.paneDrag.clear(); closePreview() }
        .onChange(of: appState.selectedWorkspace?.id) { _, _ in
            // 다음 전환의 방향을 정할 기준(이번 전환의 칩은 이미 그려졌다).
            DispatchQueue.main.async { lastWorkspaceIndex = workspaceIndex }
        }
        // 미리보던 세션이 패널로 갔거나 끝났으면 미리보기는 할 일이 끝났다.
        .onChange(of: agents.map(\.id)) { _, ids in
            if let agent = preview.agent, !ids.contains(agent.id) { closePreview() }
        }
        .focusedSceneObject(preview)
        .onDisappear { preview.close() }
    }

    private func openPreview(_ agent: ShelfAgent) {
        guard let workspace = appState.selectedWorkspace else { return }
        preview.open(agent, workingDirectory: workspace.rootPath)
    }

    private func closePreview() {
        preview.close()
    }

    /// 포커스된 패널 오른쪽에 그 세션을 연다(`split --attach`).
    private func openInPane(_ agent: ShelfAgent) {
        guard let layout = appState.selectedLayout else { return }
        let beside = appState.focusedLayoutPane ?? appState.displayedTab(of: layout)?.root.paneIDs.first
        closePreview()
        var args = ["split"]
        if let beside { args.append(beside) }
        appState.runLayoutCommand(args + ["--right", "--focus", "--attach", target(agent, in: layout)], layout: layout)
    }

    private func openInTab(_ agent: ShelfAgent) {
        guard let layout = appState.selectedLayout else { return }
        closePreview()
        appState.runLayoutCommand(["tab", "new", "--focus", "--attach", target(agent, in: layout)], layout: layout)
    }

    /// 배치와 같은 기기의 세션이면 이름만, 아니면 `NAME@HOST`.
    private func target(_ agent: ShelfAgent, in layout: WorkspaceLayout) -> String {
        agent.host.isEmpty || agent.host == layout.host ? agent.name : agent.name + "@" + agent.host
    }
}
