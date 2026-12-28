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

    var occurredAt: Date {
        switch self {
        case .question(let item), .notice(let item): return item.updatedAt
        case .agent(let agent): return agent.since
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

/// Stores only identifiers and episode timestamps, without copying messages or session data.
struct WaitingDismissals: RawRepresentable {
    var dates: [String: Date]

    init(rawValue: Data) {
        dates = (try? JSONDecoder().decode([String: Date].self, from: rawValue)) ?? [:]
    }

    var rawValue: Data { (try? JSONEncoder().encode(dates)) ?? Data() }

    func contains(_ entry: WaitingEntry) -> Bool { dates[entry.id] == entry.occurredAt }

    mutating func dismiss(_ entry: WaitingEntry, current: [WaitingEntry]) {
        dates[entry.id] = entry.occurredAt
        // Retain offline peers across refreshes without growing an unlimited history.
        guard dates.count > 256 else { return }
        let present = Set(current.map(\.id))
        let obsolete = dates.filter { !present.contains($0.key) }.sorted { $0.value < $1.value }
        for record in obsolete.prefix(dates.count - 256) { dates.removeValue(forKey: record.key) }
    }
}

struct WaitingSection: View {
    let entries: [WaitingEntry]
    var isCompact = false
    /// 로컬: 섹션 전체 숨기기(보기 메뉴·사이드바 버튼 메뉴의 "내 차례 표시"로 되살린다). nil이면 버튼이 없다.
    var hide: (() -> Void)? = nil
    @AppStorage("sidebar.waitingCollapsed") private var collapsed = false
    @AppStorage("sidebar.dismissedWaiting") private var dismissedData = Data()
    private enum Page: Equatable { case list, answer(String, fromList: Bool) }
    @State private var page: Page = .list
    @State private var presented = false
    @State private var busy = false
    @State private var failure: String?
    @State private var isHoveringHeader = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 로컬: 치운 항목은 같은 일(id와 시각)이 다시 올 때까지 빠진다.
    private var visible: [WaitingEntry] {
        let dismissals = WaitingDismissals(rawValue: dismissedData)
        return entries.filter { !dismissals.contains($0) }
    }

    private var trayAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.3, dampingFraction: 1.0)
    }

    var body: some View {
        Group {
            if !visible.isEmpty {
                if isCompact {
                    compactDock
                } else {
                    expandedDock
                }
            }
        }
        .animation(trayAnimation, value: visible.map(\.id))
        .animation(trayAnimation, value: collapsed)
        .animation(trayAnimation, value: isCompact)
        // Read the destination in the presenter: the first click may select a question and
        // open the sheet in one transaction, before the sheet has observed any state.
        .sheet(isPresented: $presented) { [page] in modal(showing: page) }
    }

    private var compactDock: some View {
        Button {
            page = .list
            failure = nil
            presented = true
        } label: {
            VStack(spacing: 2) {
                Circle()
                    .fill(Color(Chrome.accent))
                    .frame(width: 5, height: 5)
                Text("\(visible.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(Chrome.accent))
            }
            .frame(width: 30, height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(isHoveringHeader ? Chrome.hover : Chrome.pane))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { isHoveringHeader = $0 }
        .padding(.bottom, Sidebar.listInset)
        .help("내 차례 전체 보기")
        .accessibilityLabel("내 차례 \(visible.count)개 전체 보기")
        .accessibilityIdentifier("waiting.expand")
    }

    private var expandedDock: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { collapsed.toggle() } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color(Chrome.textTertiary))
                        .frame(width: 22, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(collapsed ? "내 차례 펼치기" : "내 차례 접기")
                .accessibilityLabel(collapsed ? "내 차례 펼치기" : "내 차례 접기")
                .accessibilityIdentifier("waiting.collapse")

                Button {
                    page = .list
                    failure = nil
                    presented = true
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(Chrome.accent))
                            .frame(width: 6, height: 6)
                        Text("내 차례")
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.2)
                            .foregroundStyle(Color(isHoveringHeader ? Chrome.textPrimary : Chrome.textSecondary))
                        Spacer(minLength: 4)
                        Text("\(visible.count)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color(Chrome.accent))
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Capsule().fill(Color(Chrome.accent).opacity(0.14)))
                        Image(systemName: "chevron.up")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(Chrome.textTertiary))
                    }
                    .padding(.leading, 2)
                    .padding(.trailing, hide == nil ? 10 : 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(isHoveringHeader ? Chrome.hover : .clear))
                            .padding(.vertical, 3)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .onHover { isHoveringHeader = $0 }
                .help("내 차례 전체 보기")
                .accessibilityLabel("내 차례 \(visible.count)개 전체 보기")
                .accessibilityIdentifier("waiting.expand")

                if let hide {
                    Button(action: hide) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(Chrome.textTertiary))
                            .frame(width: 24, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("내 차례 숨기기 (보기 메뉴에서 다시 표시)")
                    .accessibilityLabel("내 차례 숨기기")
                    .accessibilityIdentifier("waiting.hide")
                }
            }

            if !collapsed {
                Rectangle()
                    .fill(Color(Chrome.hairline))
                    .frame(height: 1)
                    .padding(.horizontal, 8)

                VStack(spacing: 0) {
                    ForEach(visible.prefix(3)) { entry in
                        WaitingRow(entry: entry, summary: true, activate: { activate(entry, fromList: false) },
                                   dismiss: { dismiss(entry) })
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(Chrome.pane))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
        )
        .padding(.horizontal, Sidebar.listInset)
        .padding(.bottom, Sidebar.listInset)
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
                case .answer(let id, _):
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
                Text("내 차례 · \(visible.count)")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(-0.25)
                    .foregroundStyle(Color(Chrome.textPrimary))
            case .answer(_, let fromList):
                if fromList {
                    SheetBackButton {
                        page = .list
                        failure = nil
                    }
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
            if visible.isEmpty {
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
                        ForEach(visible) { entry in
                            WaitingRow(entry: entry, summary: false, activate: { activate(entry, fromList: true) },
                                       dismiss: { dismiss(entry) })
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
            if let entry = visible.first(where: { $0.id == id }), case .question(let item) = entry {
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

    private func dismiss(_ entry: WaitingEntry) {
        guard !busy else { return }
        var dismissals = WaitingDismissals(rawValue: dismissedData)
        dismissals.dismiss(entry, current: entries)
        dismissedData = dismissals.rawValue
        if case .answer(entry.id, _) = page { page = .list }
        failure = nil
    }

    private func activate(_ entry: WaitingEntry, fromList: Bool) {
        guard !busy else { return }
        failure = nil
        switch entry {
        case .question:
            page = .answer(entry.id, fromList: fromList)
            presented = true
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
                if case .answer(_, true) = page { page = .list } else { presented = false }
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
                        .fill(Color(hovering ? Chrome.hover : Chrome.pane))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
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
    let summary: Bool
    let activate: () -> Void
    /// 로컬: 이 항목 치우기(×). nil이면 버튼이 없다.
    var dismiss: (() -> Void)? = nil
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
        HStack(spacing: summary ? 0 : 2) {
            activateButton
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: summary ? 9 : 10, weight: .medium))
                        .foregroundStyle(Color(Chrome.textTertiary))
                        .frame(width: summary ? 18 : 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("이 항목 치우기")
                .accessibilityLabel("\(name) 항목 치우기")
                .accessibilityIdentifier("waiting.dismiss.\(entry.id)")
            }
        }
    }

    private var activateButton: some View {
        Button(action: activate) {
            if summary {
                summaryContent
            } else {
                detailCardContent
            }
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hovering = $0 }
        .help("\(name) · \(host)\n\(detail)\n\(isQuestion ? "답변하기" : "칸 열기")")
        .accessibilityLabel("\(name), \(tag), \(host), \(isQuestion ? "답변하기" : "칸 열기")")
        .accessibilityIdentifier("waiting.row.\(entry.id)")
    }

    private var summaryContent: some View {
        HStack(spacing: 6) {
            if let kind = agent?.kind {
                HarnessIcon(kind: kind)
                    .foregroundStyle(Color(HarnessTint.foreground(for: kind)))
                    .frame(width: 11, height: 11)
            } else {
                Circle()
                    .fill(Color(Chrome.accent).opacity(0.65))
                    .frame(width: 5, height: 5)
                    .frame(width: 11, height: 11)
            }
            Text(name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(Chrome.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(tag)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color(Chrome.accent))
                .lineLimit(1)
                .padding(.horizontal, 5.5)
                .frame(height: 16)
                .background(Capsule().fill(Color(Chrome.accent).opacity(0.12)))
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(hovering ? Chrome.hover : .clear))
        )
        .contentShape(Rectangle())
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
