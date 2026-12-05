import SwiftUI

/// 사이드바 맨 위 "내 차례": SEOL의 답이나 손을 기다리는 에이전트(12/05 SEOL, 개편안에서 기능만 가져옴).
/// - 질문(seol-notch로 올린 것, 답을 돌려보낼 곳이 있는 알림): 누르면 그 줄에서 바로 답한다. 노치와 같은 길(AttentionAnswer).
/// - 답할 곳을 모르는 알림: 누르면 그 칸을 연다(노치와 같다).
/// - 알림 없이 막힌 에이전트(권한 화면 등): 누르면 그 칸을 앞으로(sm show).
/// 일하는 중인 에이전트는 넣지 않는다 — 여기는 SEOL이 할 일만 모으는 칸이다. 모양은 워크스페이스 줄과 같은 둥근 줄.
enum WaitingEntry: Identifiable {
    case question(AttentionItem)
    case notice(AttentionItem)
    case agent(PeerAgent)

    var id: String {
        switch self {
        case .question(let item), .notice(let item): return "n:" + item.id
        case .agent(let agent): return "a:" + agent.key
        }
    }

    @MainActor
    static func collect(notices: [AttentionItem], peers: PeerDirectory) -> [WaitingEntry] {
        let waiting = notices.filter { $0.state.needsAttention && !$0.isPing }
        var entries: [WaitingEntry] = waiting.map { AttentionAnswer.address(for: $0) != nil ? .question($0) : .notice($0) }
        let local = peers.localHostName
        for agent in peers.agents where !agent.isStale && peers.attention(of: agent).needsSEOL {
            if waiting.contains(where: { $0.refers(to: agent, localHost: local) }) { continue }
            entries.append(.agent(agent))
        }
        return entries
    }
}

struct WaitingSection: View {
    let entries: [WaitingEntry]
    @State private var expanded: String?
    @State private var sending: String?
    @State private var failure: String?
    @State private var showsAll = false
    private static let limit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("내 차례")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.2)
                    .foregroundStyle(Color(Chrome.textSecondary))
                Text("\(entries.count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(Chrome.accent))
                Spacer(minLength: 0)
                if entries.count > Self.limit {
                    Button(showsAll ? "접기" : "+\(entries.count - Self.limit)") { showsAll.toggle() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 22)

            ForEach(showsAll ? entries : Array(entries.prefix(Self.limit))) { entry in
                WaitingRow(entry: entry, expanded: expanded == entry.id, sending: sending == entry.id,
                           toggle: { toggle(entry) }, send: { send(entry, $0) }, open: { open(entry) })
            }
            .padding(.horizontal, Sidebar.listInset)

            if let failure {
                Text(failure)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.reconnectAmber)
                    .lineLimit(3)
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
            }
        }
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.16), value: expanded)
    }

    private func toggle(_ entry: WaitingEntry) {
        failure = nil
        switch entry {
        case .question: expanded = expanded == entry.id ? nil : entry.id
        case .notice, .agent: open(entry)
        }
    }

    private func send(_ entry: WaitingEntry, _ text: String) {
        guard case .question(let item) = entry, sending == nil else { return }
        sending = entry.id
        Task { @MainActor in
            do {
                try await AttentionAnswer.send(item, answer: text)
                if expanded == entry.id { expanded = nil }
                failure = nil
            } catch { failure = "답을 못 보냈어요: \(error)" }
            sending = nil
        }
    }

    private func open(_ entry: WaitingEntry) {
        Task { @MainActor in
            do {
                switch entry {
                case .question(let item), .notice(let item): try await AttentionRouter.open(item)
                case .agent(let agent): try await AttentionRouter.reveal(agent: agent)
                }
                failure = nil
            } catch { failure = "칸을 열지 못했어요: \(error)" }
        }
    }
}

private struct WaitingRow: View {
    let entry: WaitingEntry
    let expanded: Bool
    let sending: Bool
    let toggle: () -> Void
    let send: (String) -> Void
    let open: () -> Void
    @State private var hovering = false
    @ObservedObject private var peers = PeerDirectory.shared

    private var item: AttentionItem? {
        switch entry {
        case .question(let item), .notice(let item): return item
        case .agent: return nil
        }
    }
    private var agent: PeerAgent? {
        if case .agent(let agent) = entry { return agent }
        guard let item else { return nil }
        let local = peers.localHostName
        return peers.agents.first { item.refers(to: $0, localHost: local) }
    }
    /// 훅 알림의 제목은 하니스 이름("Claude Code")일 때가 있어, 가리키는 에이전트가 있으면 그 이름을 쓴다.
    private var name: String { agent?.name ?? item?.sender ?? "" }
    private var host: String {
        if let item { return item.host == "local" ? peers.localHostName : item.host }
        return agent?.host ?? ""
    }
    private var tag: String {
        if let item { return item.action ?? item.shortLabel }
        switch agent?.reason {
        case "permission": return "권한"
        case "question": return "질문"
        default: return agent?.state == .error ? "실패" : "확인"
        }
    }
    private var detail: String {
        if let item { return item.message }
        return agent?.title ?? ""
    }
    private var since: Date { item?.updatedAt ?? agent?.since ?? Date() }
    private var isQuestion: Bool { if case .question = entry { return true }; return false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        ZStack {
                            if let kind = agent?.kind {
                                HarnessIcon(kind: kind)
                                    .foregroundStyle(Color(Chrome.textSecondary))
                                    .frame(width: 11, height: 11)
                            } else {
                                Circle().fill(Color(Chrome.accent)).frame(width: 6, height: 6)
                            }
                        }
                        .frame(width: Sidebar.iconFrame, height: Sidebar.iconFrame)
                        Text(name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(Chrome.textPrimary))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(Self.age(since, now: context.date))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(Color(Chrome.textTertiary))
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        // 할 일이 길면 그것이 줄고, 기기 이름은 늘 다 보인다.
                        Text(tag)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(Chrome.accent))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 5)
                            .frame(height: 15)
                            .background(Capsule().fill(Color(Chrome.accent).opacity(0.13)))
                        Text(host)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color(Chrome.textTertiary))
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, Sidebar.iconFrame + 6)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(Chrome.textSecondary))
                            .lineLimit(expanded ? 10 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, Sidebar.iconFrame + 6)
                    }
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isQuestion ? (expanded ? "답 칸 닫기" : "여기서 답하기") : "\(name) 칸 열기")
            if expanded, let item {
                AnswerComposer(choices: item.choices ?? [], sending: sending, palette: .chrome, send: send,
                               open: open)
                    .padding(.leading, Sidebar.iconFrame + 6)
            }
        }
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: Sidebar.listCornerRadius, style: .continuous)
            .fill(Color(hovering || expanded ? Chrome.hover : Chrome.sidebar)))
        .onHover { hovering = $0 }
    }

    static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "방금" }
        if seconds < 3600 { return "\(seconds / 60)분" }
        if seconds < 86400 { return "\(seconds / 3600)시간" }
        return "\(seconds / 86400)일"
    }
}
