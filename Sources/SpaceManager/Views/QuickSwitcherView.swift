import SwiftUI

/// Rex의 세션 스위처("Filter or create…")를 sm의 말로 옮긴 빠른 이동 팔레트(⌘K).
///
/// 모든 기기(mac·arch·…)의 에이전트, 호스트별 워크스페이스, 현재 워크스페이스의 탭, 빠른 명령을
/// 한 곳에서 타이핑으로 걸러 키보드만으로 1초 안에 점프한다.
struct QuickSwitcherOverlay: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var peers = PeerDirectory.shared
    @ObservedObject private var layouts = LayoutDirectory.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var selectedID: String?
    @State private var hoverArmed = false
    @FocusState private var isSearchFocused: Bool

    private struct Entry: Identifiable {
        enum Kind {
            case agent(PeerAgent, AgentAttention)
            case workspace(Workspace)
            case tab(WorkspaceLayout.Tab, WorkspaceLayout, AgentAttention?)
            case command(symbol: String, title: String, shortcut: String?, run: () -> Void)
        }
        let id: String
        let section: String
        let title: String
        let subtitle: String?
        let kind: Kind
    }

    private var entries: [Entry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ texts: String?...) -> Bool {
            guard !trimmed.isEmpty else { return true }
            return texts.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(trimmed) }
        }

        var list: [Entry] = []

        // 1. 지금 활동·대기 중인 에이전트 (검색어가 있으면 쉬는 에이전트도 포함)
        let agents = peers.agents
            .filter { !$0.isStale }
            .map { (agent: $0, attention: peers.attention(of: $0)) }
            .filter { !trimmed.isEmpty || $0.attention >= .working }
            .filter { matches($0.agent.name, $0.agent.host, $0.agent.kind, $0.agent.reason) }
            .sorted { lhs, rhs in
                if lhs.attention != rhs.attention { return lhs.attention > rhs.attention }
                return lhs.agent.since > rhs.agent.since
            }
        for item in agents.prefix(trimmed.isEmpty ? 6 : 12) {
            let section = item.attention.needsSEOL ? "SEOL 차례" : (item.attention == .working ? "일하는 중" : "에이전트")
            list.append(Entry(
                id: "agent:" + item.agent.key,
                section: section,
                title: item.agent.name,
                subtitle: item.agent.host,
                kind: .agent(item.agent, item.attention)
            ))
        }

        // 2. 워크스페이스 (호스트별로 묶음: 이 Mac, arch, …)
        let hostOrder: [String] = {
            var seen: [String] = []
            for ws in appState.workspaces {
                let label = ws.isRemote ? (ws.remoteHost ?? "원격") : "이 Mac"
                if !seen.contains(label) { seen.append(label) }
            }
            return seen
        }()
        for hostLabel in hostOrder {
            let matched = appState.workspaces.filter { ws in
                let label = ws.isRemote ? (ws.remoteHost ?? "원격") : "이 Mac"
                return label == hostLabel && matches(ws.name, ws.effectiveLayoutName, ws.rootPath, label)
            }
            for ws in matched {
                list.append(Entry(
                    id: "ws:" + ws.id.uuidString,
                    section: hostLabel,
                    title: ws.name,
                    subtitle: ws.id == appState.selectedWorkspace?.id ? "현재" : nil,
                    kind: .workspace(ws)
                ))
            }
        }

        // 3. 현재 워크스페이스의 탭
        if let layout = appState.selectedLayout {
            for tab in layout.tabs where matches(tab.name) {
                let attention = appState.layoutRollup(tab: tab, in: layout, directory: peers)
                let isCurrent = appState.displayedTab(of: layout)?.id == tab.id
                list.append(Entry(
                    id: "tab:" + tab.id,
                    section: "현재 워크스페이스 탭",
                    title: tab.name,
                    subtitle: isCurrent ? "열림" : nil,
                    kind: .tab(tab, layout, attention)
                ))
            }
        }

        // 4. 빠른 명령
        let commands: [(String, String, String, String?, () -> Void)] = [
            ("new-ws", "folder.badge.plus", "새 워크스페이스…", "⇧⌘N", { appState.showNewWorkspaceSheet = true }),
            ("new-tab", "plus.square", "새 탭", "⌘T", {
                if let layout = appState.selectedLayout { appState.beginLayoutNewTab(in: layout) }
            }),
            ("split-h", "rectangle.split.2x1", "패널 오른쪽으로 나누기", "⌘D", { appState.splitPane(.horizontal) }),
            ("split-v", "rectangle.split.1x2", "패널 아래로 나누기", "⇧⌘D", { appState.splitPane(.vertical) }),
            ("waiting", "exclamationmark.circle", "기다리는 패널로 이동", "⌘J", { appState.focusNextWaitingPane() }),
            ("theme", "circle.lefthalf.filled", "라이트/다크 전환", nil, {
                let isDark: Bool
                switch appState.preferredAppearance {
                case "light": isDark = false
                case "dark": isDark = true
                default: isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                }
                appState.setAppearance(isDark ? "light" : "dark")
            }),
        ]
        for (id, symbol, title, shortcut, run) in commands where matches(title, shortcut) {
            list.append(Entry(id: "cmd:" + id, section: "명령", title: title, subtitle: shortcut,
                              kind: .command(symbol: symbol, title: title, shortcut: shortcut, run: run)))
        }
        return list
    }

    private func close() {
        appState.showQuickSwitcher = false
    }

    private func execute(_ entry: Entry) {
        close()
        switch entry.kind {
        case .agent(let agent, _):
            _ = appState.revealPeerAgent(agent)
        case .workspace(let workspace):
            appState.selectWorkspace(workspace)
        case .tab(let tab, let layout, _):
            appState.selectLayoutTab(tab.id, in: layout)
        case .command(_, _, _, let run):
            run()
        }
    }

    private func moveSelection(by delta: Int) {
        let list = entries
        guard !list.isEmpty else { selectedID = nil; return }
        guard let index = list.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = delta > 0 ? list.first?.id : list.last?.id
            return
        }
        selectedID = list[(index + delta + list.count) % list.count].id
    }

    private func confirmSelection() {
        let list = entries
        guard let selectedID else { return }
        // A refresh may reorder the rows, or remove the agent entirely.
        guard let selected = list.first(where: { $0.id == selectedID }) else {
            self.selectedID = list.first?.id
            return
        }
        execute(selected)
    }

    var body: some View {
        let currentEntries = entries
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: close)

            VStack(spacing: 0) {
                searchField
                Rectangle().fill(Color(Chrome.hairline)).frame(height: 1)
                if currentEntries.isEmpty {
                    Text("일치하는 항목이 없습니다")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(Chrome.textTertiary))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                } else {
                    ScrollViewReader { scroller in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(currentEntries.enumerated()), id: \.element.id) { index, entry in
                                    if index == 0 || currentEntries[index - 1].section != entry.section {
                                        Text(entry.section)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .tracking(0.2)
                                            .foregroundStyle(Color(Chrome.textTertiary))
                                            .padding(.horizontal, 10)
                                            .padding(.top, index == 0 ? 6 : 10)
                                            .padding(.bottom, 3)
                                    }
                                    QuickSwitcherRow(
                                        entry: entry,
                                        isSelected: selectedID == entry.id
                                    ) {
                                        execute(entry)
                                    }
                                    .id(entry.id)
                                    .onHover { inside in if inside && hoverArmed { selectedID = entry.id } }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.bottom, 8)
                        }
                        .scrollIndicators(.never)
                        .frame(maxHeight: 380)
                        .onAppear {
                            if let first = currentEntries.first {
                                scroller.scrollTo(first.id, anchor: .top)
                            }
                        }
                        .onChange(of: selectedID) { _, id in
                            if let id = id ?? currentEntries.first?.id { scroller.scrollTo(id, anchor: .center) }
                        }
                        .onChange(of: currentEntries.map(\.id)) { _, ids in
                            if let id = selectedID, ids.contains(id) { scroller.scrollTo(id, anchor: .center) }
                        }
                    }
                }
                Rectangle().fill(Color(Chrome.hairline)).frame(height: 1)
                footer
            }
            .frame(width: 480)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.32), radius: 28, y: 12)
            .padding(.top, 64)
            .transition(reduceMotion ? .opacity
                        : .scale(scale: 0.97, anchor: .top).combined(with: .opacity))
        }
        .onAppear {
            selectedID = currentEntries.first?.id
            hoverArmed = false
            DispatchQueue.main.async { isSearchFocused = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { hoverArmed = true }
        }
        .onChange(of: query) { _, _ in selectedID = entries.first?.id }
        .onKeyPress(.upArrow) { moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(by: 1); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.return) {
            confirmSelection()
            return .handled
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color(Chrome.textTertiary))
            TextField("워크스페이스, 에이전트, 명령 검색…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color(Chrome.textPrimary))
                .focused($isSearchFocused)
                .onSubmit(confirmSelection)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
                .buttonStyle(.plain)
                .help("검색어 지우기")
            }
            Text("esc")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(Chrome.textTertiary))
                .padding(.horizontal, 5)
                .frame(height: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(Chrome.badgeFill)))
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "이동")
            hint("↩", "열기")
            hint("esc", "닫기")
            Spacer()
            Text("⌘K")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(Chrome.textTertiary))
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color(Chrome.textSecondary))
                .padding(.horizontal, 4)
                .frame(height: 16)
                .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(Color(Chrome.badgeFill)))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Color(Chrome.textTertiary))
        }
    }

    private struct QuickSwitcherRow: View {
        let entry: Entry
        let isSelected: Bool
        let action: () -> Void

        var body: some View {
            Button(action: action) {
                HStack(spacing: 9) {
                    leadingIcon
                    Text(entry.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(Color(Chrome.textPrimary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    trailing
                }
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(isSelected ? Chrome.selection : .clear)))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
        }

        @ViewBuilder
        private var leadingIcon: some View {
            switch entry.kind {
            case .agent(let agent, _):
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(HarnessTint.background(for: agent.kind)))
                    HarnessIcon(kind: agent.kind)
                        .foregroundStyle(Color(HarnessTint.foreground(for: agent.kind)))
                        .frame(width: 10.5, height: 10.5)
                }
                .frame(width: 18, height: 18)
            case .workspace(let ws):
                Image(systemName: "folder.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(FolderTint.color(for: ws.folderColor) ?? Chrome.textSecondary))
                    .frame(width: 18, height: 18)
            case .tab:
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .frame(width: 18, height: 18)
            case .command(let symbol, _, _, _):
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .frame(width: 18, height: 18)
            }
        }

        @ViewBuilder
        private var trailing: some View {
            switch entry.kind {
            case .agent(let agent, let attention):
                HStack(spacing: 6) {
                    AgentStateMark(attention: attention)
                    Text(agent.host)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color(Chrome.textTertiary))
                    Text(PaneBadge.age(since: agent.since))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            case .workspace:
                if let subtitle = entry.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(Chrome.accent))
                }
            case .tab(_, _, let attention):
                HStack(spacing: 6) {
                    if let attention, attention >= .working {
                        AgentStateMark(attention: attention)
                    }
                    if let subtitle = entry.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(Chrome.textTertiary))
                    }
                }
            case .command(_, _, let shortcut, _):
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            }
        }
    }
}
