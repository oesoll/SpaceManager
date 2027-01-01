import SwiftUI

struct ContentView: View {
    nonisolated static let cardGap: CGFloat = 8
    nonisolated static let cardRadius: CGFloat = 12
    @EnvironmentObject private var screen: Screen
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var sidebar = false
    @State private var rail = false
    @State private var alerts = false
    @State private var settings = false

    var body: some View {
        GeometryReader { area in
            let compact = area.size.width < 700
            let id = PollID(selection: screen.selection, compact: compact, active: phase == .active,
                            generation: screen.generation)
            Group {
                if screen.client == nil {
                    Pairing()
                } else if let snapshot = screen.snapshot, !snapshot.spaces.isEmpty {
                    HStack(spacing: Self.cardGap) {
                        if !compact {
                            Sidebar(snapshot: snapshot, rail: rail, toggle: {
                                withAnimation(reduce ? nil : .snappy(duration: 0.25)) { rail.toggle() }
                            }, settings: { settings = true }, notices: { alerts = true })
                            .frame(width: rail ? 56 : min(236, max(192, area.size.width * 0.21)))
                            .background(Chrome.sidebar, in: RoundedRectangle(cornerRadius: Self.cardRadius))
                        }
                        VStack(spacing: 6) {
                            if let error = screen.error {
                                Button(action: screen.retry) {
                                    Label(error, systemImage: "arrow.clockwise").font(.footnote)
                                        .foregroundStyle(Chrome.amber).frame(maxWidth: .infinity, minHeight: 44)
                                }
                            }
                            if let active = snapshot.active, let layout = snapshot.layout {
                                WorkspaceView(snapshot: snapshot, layout: layout, tab: active,
                                              compact: compact, sidebar: { sidebar = true })
                            } else {
                                status(snapshot.issue ?? "열린 탭이 없어요.", compact: compact)
                            }
                        }
                    }
                    .padding(compact ? 5 : Self.cardGap)
                } else if let error = screen.error {
                    status(error, compact: true)
                } else if screen.snapshot?.spaces.isEmpty == true {
                    status("Mac에서 워크스페이스를 열어 주세요.", compact: false)
                } else {
                    ProgressView("Mac에 연결 중").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: id) { await screen.poll(id) }
            .onChange(of: compact) { _, _ in sidebar = false }
        }
        .background(Chrome.canvas.ignoresSafeArea())
        .foregroundStyle(Chrome.primary)
        .tint(Chrome.accent)
        .preferredColorScheme(colorScheme)
        .sheet(isPresented: $sidebar) {
            if let snapshot = screen.snapshot {
                Sidebar(snapshot: snapshot, rail: false, toggle: { sidebar = false },
                        settings: { settings = true }, notices: { alerts = true }, inSheet: true)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Chrome.sidebar)
                    .sheet(isPresented: $settings) { Settings() }
                    .sheet(isPresented: $alerts) { Notices() }
            }
        }
        .sheet(isPresented: Binding(get: { !sidebar && settings }, set: { settings = $0 })) { Settings() }
        .sheet(isPresented: Binding(get: { !sidebar && alerts }, set: { alerts = $0 })) { Notices() }
        .confirmationDialog("연결할 Mac을 변경할까요?", isPresented: Binding(
            get: { screen.invite != nil }, set: { if !$0 { screen.invite = nil } }
        ), titleVisibility: .visible, presenting: screen.invite) { invite in
            Button("이 Mac에 연결") { screen.connect(invite) }
            Button("취소", role: .cancel) { screen.invite = nil }
        } message: { invite in Text(invite.host) }
    }

    private var colorScheme: ColorScheme? {
        switch screen.snapshot?.space?.appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    private func status(_ message: String, compact: Bool) -> some View {
        ContentUnavailableView {
            Label(message, systemImage: "macbook")
        } actions: {
            Button("다시 연결", action: screen.retry).buttonStyle(.borderedProminent)
            if compact && screen.snapshot?.space != nil {
                Button("워크스페이스") { sidebar = true }
            } else { Button("연결 설정") { settings = true } }
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject private var screen: Screen
    let snapshot: Snapshot
    let rail: Bool
    let toggle: () -> Void
    let settings: () -> Void
    let notices: () -> Void
    var inSheet = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                if !rail {
                    Text("워크스페이스").font(.subheadline.weight(.semibold))
                        .foregroundStyle(Chrome.secondary).lineLimit(1).padding(.leading, 10)
                    Spacer(minLength: 0)
                }
                IconButton(title: inSheet ? "닫기" : "사이드바", image: inSheet ? "xmark" : "sidebar.left",
                           action: toggle)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(snapshot.spaces) { space in
                        let selected = space.id == snapshot.current
                        Button {
                            screen.choose(space: space.id)
                            if inSheet { toggle() }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: selected ? "folder.fill" : "folder")
                                    .foregroundStyle(Chrome.folder(space.color, selected: selected))
                                    .frame(width: 21)
                                    .overlay(alignment: .topTrailing) {
                                        if rail { Activity(state: space.state).offset(x: 7, y: -6) }
                                    }
                                if !rail {
                                    Text(space.name).font(.body.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Activity(state: space.state)
                                    Text(space.host).font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(Chrome.secondary).lineLimit(1)
                                }
                            }
                            .padding(.horizontal, rail ? 0 : 10)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .foregroundStyle(selected ? Chrome.primary : Chrome.secondary)
                            .background(selected ? Chrome.selection : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(space.name), \(space.host)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            if !snapshot.notices.isEmpty {
                Button(action: notices) {
                    HStack {
                        if !rail { Text("내 차례").font(.subheadline.weight(.medium)); Spacer() }
                        Text("\(snapshot.notices.count)").foregroundStyle(Chrome.accent).font(.headline)
                    }.padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("내 차례 \(snapshot.notices.count)개")
            }
            HStack(spacing: 0) {
                if !rail {
                    Button {
                        screen.choose(space: nil)
                        if inSheet { toggle() }
                    } label: {
                        Label("Mac 따라가기", systemImage: "macbook")
                            .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }
                    .foregroundStyle(screen.selection.workspace == nil ? Chrome.accent : Chrome.secondary)
                    .padding(.leading, 8)
                    Spacer(minLength: 0)
                }
                IconButton(title: "설정", image: "gearshape", action: settings)
            }
        }
        .foregroundStyle(Chrome.primary)
        .padding(rail ? 6 : 9)
        .padding(.top, inSheet ? 12 : 0)
    }
}

private struct Settings: View {
    @EnvironmentObject private var screen: Screen
    @Environment(\.dismiss) private var dismiss
    @AppStorage("typeSize") private var size = 14.0
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            Form {
                Section("터미널") {
                    Stepper(value: $size, in: 11...22) {
                        Text("글자 크기  \(Int(size))").font(.system(size: size, design: .monospaced))
                    }
                }
                Section {
                    LabeledContent("Mac", value: screen.client?.connection.host ?? "")
                    LabeledContent("연결", value: screen.error == nil ? (screen.client?.connection.access == nil ? "Wi-Fi" : "Cloudflare") : "재연결 중")
                    Button("다시 연결") { screen.retry(); dismiss() }
                    Button("이 기기 연결 해제", role: .destructive) { confirming = true }
                } footer: {
                    Text("모바일에서 탭과 패널을 바꿔도 Mac의 작업 화면은 유지됩니다.")
                }
            }
            .navigationTitle("설정").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("완료") { dismiss() } }
            .confirmationDialog("이 기기에서 Mac 연결을 지울까요?", isPresented: $confirming, titleVisibility: .visible) {
                Button("연결 해제", role: .destructive) { dismiss(); screen.forget() }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct Notices: View {
    @EnvironmentObject private var screen: Screen
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(screen.snapshot?.notices ?? []) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).font(.headline)
                    Text(item.message).textSelection(.enabled)
                }
            }
            .navigationTitle("내 차례")
            .toolbar { Button("완료") { dismiss() } }
        }
    }
}

private struct Pairing: View {
    @EnvironmentObject private var screen: Screen
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(["green", "orange", "purple"], id: \.self) { color in
                            HStack {
                                Image(systemName: color == "green" ? "folder.fill" : "folder")
                                    .foregroundStyle(Chrome.folder(color, selected: true))
                                Capsule().fill(Chrome.secondary.opacity(0.45)).frame(width: 34, height: 4)
                            }
                        }
                    }
                    .frame(width: 86, height: 122).background(Chrome.sidebar, in: .rect(cornerRadius: 10))
                    ZStack(alignment: .bottomLeading) {
                        Chrome.pane.overlay {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 46, weight: .light))
                                .foregroundStyle(Chrome.secondary).padding(.bottom, 18)
                        }
                        .clipShape(NotchedCardShape(cuts: CardCuts(leftStart: -1, leftEnd: 72)))
                        Text("main").font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 3)
                            .background(Chrome.accent.opacity(0.16), in: .rect(cornerRadius: 5))
                    }.frame(height: 122)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mac의 sm에 연결").font(.title.bold())
                    Text("카메라로 Mac의 연결 QR 코드를 스캔하세요.")
                        .foregroundStyle(Chrome.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mac에서 QR 열기").font(.footnote.weight(.semibold)).foregroundStyle(Chrome.secondary)
                    Text("open \"$(sm-mobile qr)\"").font(.system(.subheadline, design: .monospaced))
                        .textSelection(.enabled).padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Chrome.pane, in: .rect(cornerRadius: 12))
                }
                if screen.pairing { ProgressView("연결 중") }
                else {
                    if let error = screen.error { Text(error).font(.callout).foregroundStyle(Chrome.amber) }
                    if let code = screen.pending {
                        Button("다시 시도") { screen.connect(code) }.frame(minHeight: 44)
                    }
                    HStack {
                        Text("연결 링크").font(.callout)
                        Spacer()
                        PasteButton(payloadType: String.self) { items in
                            if let value = items.first, let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                screen.receive(url)
                            }
                        }
                    }
                }
            }.frame(maxWidth: 390).padding(28).padding(.top, 35).frame(maxWidth: .infinity)
        }
    }
}
