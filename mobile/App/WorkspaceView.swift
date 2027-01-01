import SwiftUI

struct WorkspaceView: View {
    @EnvironmentObject private var screen: Screen
    let snapshot: Snapshot
    let layout: WorkspaceLayout
    let tab: WorkspaceLayout.Tab
    let compact: Bool
    let sidebar: () -> Void

    @State private var stripWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var panes: [String] { tab.root.paneIDs }
    private var focused: String { snapshot.focus ?? panes.first ?? "" }
    private var solo: Bool {
        compact || screen.selection.single || (tab.zoom != nil && !screen.selection.unzoom)
    }

    var body: some View {
        GeometryReader { geo in
            let rect = CGRect(origin: .zero, size: geo.size)
            let frames = solo ? [focused: rect] : tab.root.frames(in: rect, gap: ContentView.cardGap)
            let switcher: CGFloat = compact && panes.count > 1 ? 90 : 0
            let available = max(72, geo.size.width - switcher - 12)
            let width = min(available, stripWidth == 0 ? available : stripWidth)
            let notch = BottomNotch(left: width + 6, right: switcher)
            ZStack(alignment: .bottomLeading) {
                ForEach(solo ? [focused] : panes, id: \.self) { pane in
                    if let frame = frames[pane], frame.width > 0, frame.height > 0 {
                        let cuts = CardCuts.of(frame: frame, in: geo.size, notch: notch)
                        PaneView(snapshot: snapshot, pane: pane, compact: compact, solo: solo,
                                 focused: pane == focused, cuts: cuts, sidebar: sidebar)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                            .id((snapshot.current ?? "") + tab.id + pane)
                    }
                }
                tabBar.frame(width: width, height: 44)
                if switcher > 0 {
                    HStack(spacing: 0) {
                        Spacer()
                        IconButton(title: "이전 패널", image: "chevron.left") { step(-1) }
                        IconButton(title: "다음 패널", image: "chevron.right") { step(1) }
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Chrome.secondary)
                }
            }.frame(width: rect.width, height: rect.height, alignment: .bottomLeading)
        }
    }

    private func step(_ direction: Int) {
        guard let index = panes.firstIndex(of: focused) else { return }
        screen.choose(pane: panes[(index + direction + panes.count) % panes.count])
    }

    private var tabBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(layout.tabs) { entry in
                        let active = entry.id == tab.id
                        Button {
                            screen.choose(tab: entry.id)
                        } label: {
                            HStack(spacing: 5) {
                                Activity(state: snapshot.priority(entry))
                                Text(entry.name).font(.subheadline.weight(active ? .semibold : .regular))
                                    .foregroundStyle(active ? Chrome.primary : Chrome.secondary)
                                    .lineLimit(1).truncationMode(.tail)
                                    .frame(maxWidth: 155)
                            }
                            .padding(.horizontal, 11)
                            .frame(minWidth: 44, minHeight: 31)
                            .background(active ? Chrome.accent.opacity(0.16) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .id(entry.id)
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 3)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
            }
            .onChange(of: tab.id, initial: true) { _, value in
                withAnimation(reduce ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(value, anchor: .center) }
            }
        }
    }
}

private struct PaneView: View {
    @EnvironmentObject var screen: Screen
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("typeSize") private var typeSize = 14.0
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    let snapshot: Snapshot
    let pane: String
    let compact, solo, focused: Bool
    var cuts: CardCuts
    let sidebar: () -> Void
    @State private var away = false
    @State private var jump = 0
    @State private var plain = false

    private var panes: [String] { snapshot.active?.root.paneIDs ?? [] }
    private var detail: Detail? { snapshot.details?[pane] }
    private var frame: Frame? { snapshot.frames?[pane] }
    private var canLoad: Bool { frame?.more == true && (!focused || screen.selection.lines < 1500) }
    private var shape: NotchedCardShape {
        var mobile = cuts
        mobile.depth = 44
        return NotchedCardShape(cuts: mobile)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack(alignment: .bottomTrailing) {
                if let frame {
                    if frame.text.isEmpty {
                        Text(frame.issue ?? (detail?.state == "gone" ? "저장된 화면이 없어요." : "아직 대화가 없어요."))
                            .font(.callout).foregroundStyle(Chrome.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if !plain {
                        Conversation(frame: frame, kind: detail?.kind ?? "unknown",
                                     fontSize: typeSize * scale + 1, focused: focused, canLoad: canLoad,
                                     older: { screen.older(pane) }, select: { screen.choose(pane: pane) })
                            .id(detail?.identity ?? pane)
                    } else {
                        Terminal(frame: frame, size: typeSize * scale, focused: focused, canLoad: canLoad,
                                 older: { screen.older(pane) }, select: { screen.choose(pane: pane) },
                                 away: $away, jump: jump)
                        if away {
                            IconButton(title: "최신 내용", image: "arrow.down") { jump += 1 }
                                .background(Chrome.raised, in: Circle()).shadow(radius: 5)
                                .padding(10)
                        }
                    }
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            if focused && frame?.issue == nil {
                if let key = detail?.identity {
                    Composer(pane: pane, key: key, name: snapshot.name(pane)).id(key)
                } else if detail?.state == "blocked" {
                    Text("Mac에서 승인 또는 질문을 확인해 주세요.").font(.caption)
                        .foregroundStyle(Chrome.amber).padding(8)
                } else if detail?.state == "gone" {
                    Text("종료된 세션").font(.caption).foregroundStyle(Chrome.secondary).padding(8)
                }
            }
        }
        .padding(.bottom, cuts.isEmpty ? 0 : 44)
        .background(Chrome.pane)
        .clipShape(shape)
        .overlay {
            if focused && panes.count > 1 {
                shape.strokeBorder(Chrome.accent.opacity(contrast == .increased ? 1 : 0.53), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            if compact {
                Button(action: sidebar) {
                    HStack(spacing: 7) {
                        Image(systemName: "sidebar.left")
                        if let space = snapshot.space {
                            Image(systemName: "folder.fill").foregroundStyle(Chrome.folder(space.color, selected: true))
                                .font(.caption)
                            Text(space.name).lineLimit(1).font(.subheadline.weight(.semibold))
                                .truncationMode(.middle)
                        }
                    }.frame(minHeight: 44).padding(.horizontal, 12).contentShape(Rectangle())
                }.accessibilityLabel("워크스페이스, " + (snapshot.space?.name ?? ""))
            }
            Spacer(minLength: 4)
            Menu {
                Section(detail?.kind == "unknown" ? "패널" : detail?.kind ?? "패널") {
                    Button(plain ? "대화로 보기" : "터미널로 보기", systemImage: plain ? "text.bubble" : "terminal") {
                        plain.toggle()
                    }
                    if canLoad { Button("이전 내용 더 보기", systemImage: "clock") { screen.older(pane) } }
                    if !compact && panes.count > 1 {
                        Button(solo ? "분할로 보기" : "이 패널만 보기",
                               systemImage: solo ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right") {
                            screen.choose(pane: pane, zoom: !solo, unzoom: solo)
                        }
                    }
                    if let body = frame?.text, !body.isEmpty {
                        Button("화면 텍스트 복사", systemImage: "doc.on.doc") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": body]], options: [.localOnly: true])
                        }
                    }
                }
                if panes.count > 1 {
                    Section("패널") {
                        ForEach(panes, id: \.self) { item in
                            Button {
                                screen.choose(pane: item, zoom: solo && !compact, unzoom: !solo)
                            } label: {
                                if item == snapshot.focus { Label(snapshot.name(item), systemImage: "checkmark") }
                                else { Text(snapshot.name(item)) }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Activity(state: detail?.state)
                    Text(snapshot.name(pane)).font(.caption.weight(.semibold)).lineLimit(1)
                        .truncationMode(.middle).layoutPriority(-1)
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Chrome.secondary)
                }
                .foregroundStyle(focused ? Chrome.primary : Chrome.secondary)
                .padding(.vertical, 6).padding(.horizontal, 10)
                .background(Chrome.raised, in: Capsule())
                .frame(minWidth: 44, minHeight: 44).padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(snapshot.name(pane) + ", 패널 메뉴")
            .frame(maxWidth: compact ? 190 : .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
    }
}
