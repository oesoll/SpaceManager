import SwiftUI

/// 사이드바 하단 "내 차례": SEOL의 답이나 손을 기다리는 에이전트.
/// - 답을 돌려보낼 곳이 있는 질문: 모달에서 답한다. 전송은 노치와 같은 길(AttentionAnswer).
/// - 답할 곳을 모르는 알림: 누르면 그 칸을 연다(노치와 같다).
/// - 알림 없이 막힌 에이전트(권한 화면 등): 누르면 그 칸을 앞으로(sm show).
/// 일하는 중인 에이전트는 넣지 않는다 — 여기는 SEOL이 할 일만 모으는 칸이다.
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
    var isCompact = false
    private enum Page: Equatable { case list, answer(String) }
    @State private var page: Page = .list
    @State private var presented = false
    @State private var busy = false
    @State private var failure: String?
    @State private var isHoveringHeader = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trayAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.3, dampingFraction: 1.0)
    }

    var body: some View {
        Group {
            if !entries.isEmpty {
                Button {
                    page = .list
                    failure = nil
                    presented = true
                } label: {
                    HStack(spacing: 6) {
                        if !isCompact {
                            Text("내 차례")
                            Spacer(minLength: 2)
                        }
                        Text("\(entries.count)")
                            .monospacedDigit()
                            .foregroundStyle(Color(Chrome.accent))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(isHoveringHeader ? Chrome.textPrimary : Chrome.textSecondary))
                    .padding(.horizontal, isCompact ? 0 : 10)
                    .frame(maxWidth: .infinity, minHeight: Sidebar.rowHeight)
                    .background(Color(isHoveringHeader ? Chrome.hover : .clear),
                                in: RoundedRectangle(cornerRadius: Sidebar.listCornerRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .onHover { isHoveringHeader = $0 }
                .padding(.horizontal, Sidebar.listInset)
                .padding(.bottom, Sidebar.listInset)
                .help("내 차례 전체 보기")
                .accessibilityLabel("내 차례 \(entries.count)개 전체 보기")
                .accessibilityIdentifier("waiting.expand")
            }
        }
        .animation(trayAnimation, value: entries.isEmpty)
        .sheet(isPresented: $presented) { [page] in modal(showing: page) }
    }

    private func modal(showing destination: Page) -> some View {
        VStack(spacing: 0) {
            modalHeader(for: destination)
                .disabled(busy)

            Rectangle()
                .fill(Color(Chrome.hairline))
                .frame(height: 1)

            Group {
                switch destination {
                case .list:
                    listBody
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: -10)))
                case .answer(let id):
                    answerBody(id: id)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 10)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 1.0),
                       value: destination)

            if let failure {
                failureBanner(failure)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
        .frame(width: 460, height: 420)
        .background(Color(Chrome.sidebar))
        .interactiveDismissDisabled(busy)
    }

    private func modalHeader(for destination: Page) -> some View {
        HStack(spacing: 8) {
            switch destination {
            case .list:
                Text("내 차례 · \(entries.count)")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(Color(Chrome.textPrimary))
            case .answer:
                SheetBackButton {
                    page = .list
                    failure = nil
                }
                Text("답변하기")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(Color(Chrome.textPrimary))
            }
            Spacer()
            SheetCloseButton { presented = false }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var listBody: some View {
        Group {
            if entries.isEmpty {
                VStack {
                    Spacer()
                    Text("기다리는 항목이 없습니다.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color(Chrome.textTertiary))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(entries) { entry in
                            WaitingRow(entry: entry) { activate(entry) }
                        }
                    }
                    .padding(14)
                }
                .scrollIndicators(.never)
                .disabled(busy)
            }
        }
    }

    private func answerBody(id: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let entry = entries.first(where: { $0.id == id }), case .question(let item) = entry {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(item.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(Chrome.textPrimary))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(WaitingRow.age(item.updatedAt, now: context.date))
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(Color(Chrome.textTertiary))
                        }
                    }

                    ScrollView {
                        Text(item.message)
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .foregroundStyle(Color(Chrome.textPrimary))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.never)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(Chrome.pane))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )

                AnswerComposer(choices: item.choices ?? [], sending: busy, palette: .chrome,
                               send: { send(item, $0) }, open: { open(entry) })
                    .id(item.id)
            } else {
                Spacer()
                Text("더 이상 답변을 기다리지 않습니다.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(Chrome.textTertiary))
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            }
        }
        .padding(16)
    }

    private func failureBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.reconnectAmber)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color(Chrome.textPrimary))
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(Chrome.raised))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.reconnectAmber.opacity(0.45), lineWidth: 1)
        )
    }

    private func activate(_ entry: WaitingEntry) {
        guard !busy else { return }
        failure = nil
        switch entry {
        case .question:
            page = .answer(entry.id)
        case .notice, .agent: open(entry)
        }
    }

    private func send(_ item: AttentionItem, _ text: String) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await AttentionAnswer.send(item, answer: text)
                page = .list
            } catch { failure = "답을 못 보냈어요: \(error)" }
        }
    }

    private func open(_ entry: WaitingEntry) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                switch entry {
                case .question(let item), .notice(let item): try await AttentionRouter.open(item)
                case .agent(let agent): try await AttentionRouter.reveal(agent: agent)
                }
                presented = false
            } catch {
                if !presented { page = .list; presented = true }
                failure = "칸을 열지 못했어요: \(error)"
            }
        }
    }
}

private struct SheetBackButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(hovering ? Chrome.textPrimary : Chrome.textSecondary))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(hovering ? Chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .accessibilityLabel("전체 목록으로")
    }
}

private struct SheetCloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("닫기")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hovering ? Chrome.textPrimary : Chrome.textSecondary))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(hovering ? Chrome.hover : Chrome.pane))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .keyboardShortcut(.cancelAction)
    }
}

private struct WaitingRow: View {
    let entry: WaitingEntry
    let activate: () -> Void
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
        Button(action: activate) {
            detailCardContent
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .help("\(name) · \(host)\n\(detail)\n\(isQuestion ? "답변하기" : "칸 열기")")
        .accessibilityLabel("\(name), \(tag), \(host), \(isQuestion ? "답변하기" : "칸 열기")")
        .accessibilityIdentifier("waiting.row.\(entry.id)")
    }

    private var detailCardContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let kind = agent?.kind {
                    HarnessIcon(kind: kind)
                        .foregroundStyle(Color(HarnessTint.foreground(for: kind)))
                        .frame(width: 12, height: 12)
                }
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(Chrome.textPrimary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !host.isEmpty {
                    Text(host)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color(Chrome.textTertiary))
                        .padding(.horizontal, 5.5)
                        .frame(height: 16)
                        .background(Capsule().fill(Color(Chrome.badgeFill)))
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(Self.age(since, now: context.date))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
                Spacer(minLength: 4)
                Text(isQuestion ? "답변하기" : "칸 열기")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(isQuestion ? Chrome.accent : Chrome.textSecondary))
                    .padding(.horizontal, 7)
                    .frame(height: 19)
                    .background(
                        Capsule()
                            .fill(isQuestion ? Color(Chrome.accent).opacity(0.14) : Color(Chrome.badgeFill))
                    )
                    .lineLimit(1)
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hovering ? Chrome.hover : Chrome.pane))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }

    static func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "방금" }
        if seconds < 3600 { return "\(seconds / 60)분" }
        if seconds < 86400 { return "\(seconds / 3600)시간" }
        return "\(seconds / 86400)일"
    }
}
