import SwiftUI

/// 확정하기 전에는 배치를 쓰지 않는다. 새 자리에서 셸, 하니스, 또는 기존 세션을 연다.
struct AgentPickerView: View {
    let destination: String
    let shellDirectory: String
    let harnessDirectory: String
    @ObservedObject var context: AgentPickerContext
    /// 이름 기본값을 만든다(엔진마다 다르다). 이미 있는 이름과 겹치지 않게 부르는 쪽이 번호를 붙인다.
    let suggestName: (AgentEngine) -> String
    let onLaunch: (LayoutTerminalLaunch) -> Void
    let onCancel: () -> Void

    @State private var engine: AgentEngine
    @State private var showsShell = false
    @State private var modelID: String
    @State private var effort: AgentEffort
    @State private var name: String
    @State private var nameEdited = false
    @FocusState private var nameFocused: Bool
    @Namespace private var modeNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(destination: String, shellDirectory: String, harnessDirectory: String,
         context: AgentPickerContext, initial: AgentPickerDefaults,
         suggestName: @escaping (AgentEngine) -> String,
         onLaunch: @escaping (LayoutTerminalLaunch) -> Void,
         onCancel: @escaping () -> Void) {
        self.destination = destination
        self.shellDirectory = shellDirectory
        self.harnessDirectory = harnessDirectory
        self.context = context
        self.suggestName = suggestName
        self.onLaunch = onLaunch
        self.onCancel = onCancel
        _engine = State(initialValue: initial.engine)
        _modelID = State(initialValue: initial.modelID)
        _effort = State(initialValue: initial.effort)
        _name = State(initialValue: suggestName(initial.engine))
    }

    private enum Mode: Hashable {
        case shell
        case engine(AgentEngine)
    }

    private var selectedMode: Mode { showsShell ? .shell : .engine(engine) }
    private var activeDirectory: String { showsShell ? shellDirectory : harnessDirectory }
    private var models: [AgentModelChoice] { context.models(for: engine) }
    private var model: AgentModelChoice? { models.first { $0.id == modelID } ?? models.first }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var canOpen: Bool { showsShell || (!trimmedName.isEmpty && model != nil) }
    private var switchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            modeRail
            modeBody
                .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.3, dampingFraction: 1.0),
                           value: selectedMode)

            if !context.backgroundSessions.isEmpty {
                backgroundSection
            }

            footer
        }
        .padding(24)
        .frame(maxWidth: 420, alignment: .leading)
        .onAppear { nameFocused = !showsShell }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("터미널 열기")
                .font(.system(size: 15, weight: .semibold))
                .tracking(-0.25)
                .foregroundStyle(Color(Chrome.textPrimary))
            Text(destination)
                .font(.system(size: 12))
                .foregroundStyle(Color(Chrome.textSecondary))
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5, weight: .medium))
                Text(abbreviatedPath(activeDirectory))
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(Color(Chrome.textTertiary))
            .padding(.top, 2)
            .help(activeDirectory)
        }
    }

    private var modeRail: some View {
        HStack(spacing: 3) {
            modeSegment(
                id: .shell,
                title: "셸",
                isSelected: showsShell,
                tint: nil
            ) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .medium))
            } action: {
                withAnimation(switchAnimation) {
                    showsShell = true
                    nameFocused = false
                }
            }

            ForEach(AgentEngine.allCases) { candidate in
                let isSelected = !showsShell && engine == candidate
                modeSegment(
                    id: .engine(candidate),
                    title: candidate.title,
                    isSelected: isSelected,
                    tint: HarnessTint.foreground(for: candidate.rawValue)
                ) {
                    HarnessIcon(kind: candidate.rawValue)
                        .frame(width: 12, height: 12)
                } action: {
                    withAnimation(switchAnimation) {
                        showsShell = false
                        select(candidate)
                    }
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(Chrome.sidebar))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func modeSegment<Icon: View>(
        id: Mode,
        title: String,
        isSelected: Bool,
        tint: NSColor?,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                icon()
                    .foregroundStyle(Color(isSelected ? (tint ?? Chrome.textPrimary) : Chrome.textTertiary))
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(Color(isSelected ? Chrome.textPrimary : Chrome.textSecondary))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(Chrome.raised))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                        )
                        .matchedGeometryEffect(id: "mode-pill", in: modeNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }

    @ViewBuilder
    private var modeBody: some View {
        if showsShell {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(Chrome.raised))
                    Image(systemName: "terminal")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(Chrome.textPrimary))
                }
                .frame(width: 30, height: 30)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(abbreviatedPath(shellDirectory))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color(Chrome.textPrimary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("기본 셸이 이 폴더에서 열립니다")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(Chrome.textSecondary))
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(cardSurface)
            .overlay(cardRim)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        } else {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    FieldLabel("모델")
                    HStack(spacing: 12) {
                        PlainMenu(title: model?.name ?? "—") {
                            ForEach(models) { option in
                                Button(option.name) { modelID = option.id; constrainEffort() }
                            }
                        }
                        FieldLabel("Effort")
                        PlainMenu(title: effort.displayName) {
                            ForEach(model?.efforts ?? AgentEffort.allCases) { level in
                                Button(level.displayName) { effort = level }
                            }
                        }
                    }
                }
                GridRow {
                    FieldLabel("이름")
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("", text: $name)
                            .accessibilityLabel("이름")
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Color(Chrome.textPrimary))
                            .focused($nameFocused)
                            .onChange(of: name) { _, value in nameEdited = value != suggestName(engine) }
                            .onSubmit(open)
                        Rectangle()
                            .fill(Color(nameFocused ? Chrome.accent.withAlphaComponent(0.75) : Chrome.hairline))
                            .frame(height: nameFocused ? 1.5 : 1)
                            .animation(.easeOut(duration: 0.14), value: nameFocused)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(14)
            .background(cardSurface)
            .overlay(cardRim)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
        }
    }

    private var backgroundSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle()
                .fill(Color(Chrome.hairline))
                .frame(height: 1)
                .padding(.bottom, 6)
            Text("뒤에서 도는 세션 가져오기")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.2)
                .foregroundStyle(Color(Chrome.textSecondary))
                .padding(.bottom, 2)
            VStack(spacing: 2) {
                ForEach(context.backgroundSessions) { session in
                    BackgroundSessionRow(session: session) { onLaunch(.attach(session)) }
                        .disabled(context.isLaunching)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let error = context.error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.reconnectAmber)
                    .lineLimit(2)
            } else if context.isLaunching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("띄우는 중…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            }
            Spacer()
            Button(action: onCancel) {
                Text("취소")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .keyboardShortcut(.cancelAction)
            .disabled(context.isLaunching)

            Button(action: open) {
                Text("열기")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color(Chrome.accent).opacity(canOpen && !context.isLaunching ? 1 : 0.4))
                    )
            }
            .buttonStyle(PressScaleStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!canOpen || context.isLaunching)
        }
        .padding(.top, 2)
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(Chrome.sidebar))
    }

    private var cardRim: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func select(_ candidate: AgentEngine) {
        guard candidate != engine else { return }
        engine = candidate
        let list = context.models(for: candidate)
        modelID = list.first?.id ?? ""
        constrainEffort()
        if !nameEdited { name = suggestName(candidate) }
    }

    private func constrainEffort() {
        guard let model, !model.efforts.contains(effort) else { return }
        effort = model.defaultEffort ?? model.efforts.first ?? .high
    }

    private func open() {
        guard canOpen, !context.isLaunching else { return }
        if showsShell {
            onLaunch(.shell)
        } else if let model {
            onLaunch(.harness(.init(engine: engine, modelID: model.id, effort: effort, name: trimmedName)))
        }
    }
}

/// 상자 하나의 데이터. 목록은 뒤에서 읽어 오고, 띄우는 동안·실패를 상자 안에 보인다.
final class AgentPickerContext: ObservableObject {
    @Published var claudeModels: [AgentModelChoice]
    @Published var codexModels: [AgentModelChoice]
    @Published var agyModels: [AgentModelChoice]
    @Published var backgroundSessions: [AgentPickerSession] = []
    @Published var isLaunching = false
    @Published var error: String?

    init(claudeModels: [AgentModelChoice], codexModels: [AgentModelChoice], backgroundSessions: [AgentPickerSession] = []) {
        self.claudeModels = claudeModels
        self.codexModels = codexModels
        self.agyModels = AgentModelCatalog.agyFallback()
        self.backgroundSessions = backgroundSessions
        // agy lists its models over the network (`agy models`): the box opens with the fallback and swaps them in.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let agy = AgentModelCatalog.agy()
            guard !agy.isEmpty else { return }
            DispatchQueue.main.async { self?.agyModels = agy }
        }
    }

    func models(for engine: AgentEngine) -> [AgentModelChoice] {
        switch engine {
        case .claude: claudeModels
        case .codex: codexModels
        case .agy: agyModels
        }
    }
}

enum AgentEngine: String, CaseIterable, Identifiable, Codable {
    case claude, codex, agy
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "agy"
        }
    }
}

struct AgentModelChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let efforts: [AgentEffort]
    var defaultEffort: AgentEffort?
}

struct AgentLaunchSpec: Equatable {
    let engine: AgentEngine
    let modelID: String
    let effort: AgentEffort
    let name: String
}

/// 이 워크스페이스에서 패널 없이 도는(또는 끝난) 세션.
struct AgentPickerSession: Identifiable, Equatable {
    /// 세션 층의 status 그대로: 도는 중, 일부러 끝냄, 기기가 꺼지는 등으로 죽음.
    enum Status: Equatable { case running, ended, dead }
    let name: String
    let engine: AgentEngine
    let status: Status
    var lastActive: Date?
    var attention: AgentAttention?
    var id: String { name }
}

/// 마지막으로 고른 엔진·모델·effort. 다음 상자가 이것으로 시작한다.
struct AgentPickerDefaults: Codable, Equatable {
    var engine: AgentEngine
    var modelID: String
    var effort: AgentEffort

    private static let key = "agentPicker.last"

    static func load(fallback: AgentPickerDefaults) -> AgentPickerDefaults {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(AgentPickerDefaults.self, from: data) else { return fallback }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - 조각

private struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color(Chrome.textTertiary))
    }
}

/// 둥근 알약 메뉴. 값과 작은 위아래 화살표만 담고, 누르는 순간 반응한다.
private struct PlainMenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var isHovering = false

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(Chrome.textPrimary))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color(Chrome.textTertiary))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(isHovering ? Chrome.hover : Chrome.raised))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
            )
        }
        .menuStyle(.button)
        .buttonStyle(PressScaleStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
    }
}

private struct BackgroundSessionRow: View {
    let session: AgentPickerSession
    let action: () -> Void
    @State private var isHovering = false

    private var statusText: String {
        switch session.status {
        case .running:
            return session.attention.map(AgentStateMark.spokenName) ?? "도는 중"
        case .ended, .dead:
            let when = session.lastActive.map { PaneBadge.age(since: $0) + " 전" } ?? ""
            return [session.status == .dead ? "멈춤" : "끝남", when, "되살리기"].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                HarnessIcon(kind: session.engine.rawValue)
                    .foregroundStyle(Color(HarnessTint.foreground(for: session.engine.rawValue)))
                    .frame(width: 12, height: 12)
                AgentStateMark(attention: session.status == .running ? session.attention : nil)
                Text(session.name)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Color(session.status == .running ? Chrome.textPrimary : Chrome.textSecondary))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(statusText)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(Chrome.textTertiary))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(isHovering ? Chrome.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { isHovering = $0 }
    }
}
