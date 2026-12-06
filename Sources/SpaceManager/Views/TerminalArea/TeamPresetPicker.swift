import SwiftUI

struct TeamPresetPicker: View {
    private let destination: TeamPresetCommand.Destination
    private let onDismiss: () -> Void
    private let command = TeamPresetCommand()
    private let store = TeamPresetFavorites()

    @State private var catalog: [TeamPreset] = []
    @State private var favorites: [TeamPreset] = []
    @State private var draft: TeamPreset?
    @State private var teamName: String
    @State private var favoriteName = ""
    @State private var editing = false
    @State private var loading = true
    @State private var launching = false
    @State private var launchFinishedWithIssues = false
    @State private var catalogIssue: String?
    @State private var favoriteIssue: String?
    @State private var issue: String?
    @State private var claudeModels = AgentModelCatalog.claudeFallback()
    @State private var codexModels = AgentModelCatalog.codex()
    @FocusState private var nameFocused: Bool
    @Namespace private var layoutNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(ws: String, tabID: String, onDismiss: @escaping () -> Void) {
        self.init(ws: ws, tabID: tabID, workingDirectory: nil, onDismiss: onDismiss)
    }

    init(ws: String, tabID: String, workingDirectory: URL?, onDismiss: @escaping () -> Void) {
        destination = .init(ws: ws, tabID: tabID, workingDirectory: workingDirectory)
        self.onDismiss = onDismiss
        // Team launch names are global on the host, not scoped to the tab.
        _teamName = State(initialValue: "team-" + UUID().uuidString.prefix(8).lowercased())
    }

    private var allPresets: [TeamPreset] { catalog + favorites }
    private var trimmedName: String { teamName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedFavoriteName: String { favoriteName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canLaunch: Bool {
        !loading && !launching && !launchFinishedWithIssues
            && !trimmedName.isEmpty && !trimmedName.hasPrefix("-") && draft?.isComplete == true
    }

    private var motionSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.3, dampingFraction: 1.0)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if loading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("orch 프리셋 읽는 중…")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Color(Chrome.textSecondary))
                        }
                        .padding(.vertical, 12)
                    } else {
                        if let catalogIssue {
                            VStack(alignment: .leading, spacing: 10) {
                                problem(catalogIssue)
                                Button("프리셋 다시 읽기") { Task { await load() } }
                                    .buttonStyle(ChromeSecondaryButtonStyle())
                                    .disabled(launching || launchFinishedWithIssues)
                            }
                        }
                        if let favoriteIssue { problem(favoriteIssue) }
                        if !allPresets.isEmpty { settings }
                    }
                    if let issue { problem(issue) }
                }
                .frame(maxWidth: 540, alignment: .leading)
                .padding(26)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)

            Rectangle()
                .fill(Color(Chrome.hairline))
                .frame(height: 1)

            footer
        }
        .task {
            async let modelsLoad: [AgentModelChoice] = Task.detached(priority: .userInitiated) {
                AgentModelCatalog.claude()
            }.value
            if loading { await load() }
            let discovered = await modelsLoad
            if !discovered.isEmpty { claudeModels = discovered }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("팀 열기")
                .font(.system(size: 16, weight: .semibold))
                .tracking(-0.25)
                .foregroundStyle(Color(Chrome.textPrimary))
            Text("\(destination.ws) · 새 탭에서 열기")
                .font(.system(size: 12))
                .foregroundStyle(Color(Chrome.textSecondary))
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            presetGrid

            if let draft {
                if let about = draft.about, !about.isEmpty {
                    Text(about)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(Chrome.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                }

                layoutSection(for: draft)
                teamNameAndEditorToggle
                if editing, let binding = Binding($draft) {
                    editorSection(binding: binding, draft: draft)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                }
            }
        }
        .animation(motionSpring, value: editing)
        .disabled(launching || launchFinishedWithIssues)
    }

    private var presetGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(allPresets) { preset in
                let isSelected = draft?.id == preset.id
                let isFavorite: Bool = {
                    if case .favorite = preset.id { return true }
                    return false
                }()
                PresetCard(
                    preset: preset,
                    isSelected: isSelected,
                    isFavorite: isFavorite,
                    claudeModels: claudeModels,
                    codexModels: codexModels,
                    action: { select(preset.id) }
                )
                .contextMenu {
                    if isFavorite {
                        Button("즐겨찾기 삭제", role: .destructive) { removeFavorite(preset) }
                    }
                }
            }
        }
    }

    private func layoutSection(for draft: TeamPreset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(TeamPaneLayout.allCases) { layout in
                        let isSelected = draft.layout == layout
                        Button {
                            withAnimation(motionSpring) {
                                self.draft?.layout = layout
                            }
                        } label: {
                            LayoutGlyph(layout: layout)
                                .foregroundStyle(Color(isSelected ? Chrome.textPrimary : Chrome.textTertiary))
                                .frame(width: 28, height: 22)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Color(Chrome.raised))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                                            )
                                            .matchedGeometryEffect(id: "layout-pill", in: layoutNamespace)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleStyle())
                        .help(layout.title)
                        .accessibilityLabel(layout.title)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(Chrome.sidebar))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )

                Text(draft.layout.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            TeamPresetLayoutPreview(preset: draft, claudeModels: claudeModels, codexModels: codexModels)
        }
    }

    private var teamNameAndEditorToggle: some View {
        HStack(spacing: 12) {
            Text("팀 이름")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(Chrome.textTertiary))

            VStack(alignment: .leading, spacing: 3) {
                TextField("팀 이름", text: $teamName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color(Chrome.textPrimary))
                    .focused($nameFocused)
                    .onSubmit(launch)
                Rectangle()
                    .fill(Color(nameFocused ? Chrome.accent.withAlphaComponent(0.75) : Chrome.hairline))
                    .frame(height: nameFocused ? 1.5 : 1)
                    .animation(.easeOut(duration: 0.14), value: nameFocused)
            }

            Button {
                withAnimation(motionSpring) { editing.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text("구성원 편집")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(editing ? 180 : 0))
                }
                .foregroundStyle(Color(editing ? Chrome.textPrimary : Chrome.textSecondary))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(editing ? Chrome.raised : Chrome.sidebar))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
        }
    }

    private func editorSection(binding: Binding<TeamPreset>, draft: TeamPreset) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TeamPresetEditor(draft: binding, claudeModels: claudeModels, codexModels: codexModels)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("즐겨찾기 이름", text: $favoriteName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(Chrome.textPrimary))
                        .onSubmit(saveFavorite)
                    Rectangle()
                        .fill(Color(Chrome.hairline))
                        .frame(height: 1)
                }

                Button("즐겨찾기 저장", action: saveFavorite)
                    .buttonStyle(ChromeSecondaryButtonStyle())
                    .disabled(trimmedFavoriteName.isEmpty || !draft.isComplete)
            }
            .padding(.top, 2)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if launching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("팀 준비 중…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            }
            Spacer()
            Button(action: onDismiss) {
                Text(launchFinishedWithIssues ? "닫기" : "취소")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(Chrome.textSecondary))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .keyboardShortcut(.cancelAction)
            .disabled(launching)

            if !launchFinishedWithIssues {
                Button(action: launch) {
                    Text("팀 열기")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(Chrome.accent).opacity(canLaunch ? 1 : 0.4))
                        )
                }
                .buttonStyle(PressScaleStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canLaunch)
            }
        }
        .frame(maxWidth: 540)
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private func problem(_ text: String) -> some View {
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
        .padding(11)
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

    private func load() async {
        loading = true
        catalogIssue = nil
        favoriteIssue = nil
        defer { loading = false }
        do { favorites = try store.load() }
        catch { favoriteIssue = "즐겨찾기를 읽을 수 없습니다: \(error.localizedDescription)" }
        do {
            catalog = try await command.catalog()
            if catalog.isEmpty { catalogIssue = "orch가 팀 프리셋을 반환하지 않았습니다." }
        } catch {
            catalogIssue = "orch 프리셋을 읽을 수 없습니다: \(error.localizedDescription)"
        }
        if draft == nil || !allPresets.contains(where: { $0.id == draft?.id }) {
            draft = allPresets.first
        }
        nameFocused = draft != nil
    }

    private func select(_ id: TeamPreset.ID?) {
        guard id != draft?.id, let preset = allPresets.first(where: { $0.id == id }) else { return }
        withAnimation(motionSpring) {
            draft = preset
        }
        issue = nil
        favoriteName = ""
    }

    private func saveFavorite() {
        guard editing, !launching, !launchFinishedWithIssues, let draft else { return }
        do {
            favorites = try store.add(draft, named: favoriteName)
            self.draft = favorites.last
            favoriteName = ""
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func removeFavorite(_ preset: TeamPreset) {
        guard !launching else { return }
        do {
            favorites = try store.remove(id: preset.id)
            if draft?.id == preset.id {
                draft = allPresets.first
            }
        } catch { issue = error.localizedDescription }
    }

    private func launch() {
        guard canLaunch, let draft else { return }
        let name = trimmedName
        let original = catalog.first { $0.id == draft.id }
        launching = true
        issue = nil
        Task {
            defer { launching = false }
            do {
                let result = try await command.launch(name: name, destination: destination, draft: draft, original: original)
                if result.confirmsFill(of: destination.tabID, memberCount: draft.workers.count + 1) {
                    onDismiss()
                } else {
                    launchFinishedWithIssues = result.didStartTeam || result.errors.isEmpty
                    var details = result.errors.map { error in
                        error.session.map { "\($0): \(error.error)" } ?? error.error
                    }
                    if details.isEmpty { details.append("요청한 탭에 팀이 모두 열렸는지 확인할 수 없습니다.") }
                    if !result.detachedSessions.isEmpty {
                        details.append("시작됐지만 탭에 붙지 않은 세션: \(result.detachedSessions.joined(separator: ", "))")
                        details.append("터미널 열기 → 뒤에서 도는 세션 가져오기에서 붙일 수 있습니다.")
                    }
                    issue = details.joined(separator: "\n")
                }
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct PresetCard: View {
    let preset: TeamPreset
    let isSelected: Bool
    let isFavorite: Bool
    let claudeModels: [AgentModelChoice]
    let codexModels: [AgentModelChoice]
    let action: () -> Void
    @State private var isHovering = false

    private var workerGroups: [(role: TeamKind.Role, count: Int)] {
        var groups: [(role: TeamKind.Role, count: Int)] = []
        for worker in preset.workers {
            if let index = groups.firstIndex(where: { $0.role == worker }) {
                groups[index].count += 1
            } else {
                groups.append((worker, 1))
            }
        }
        return groups
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(Chrome.accent))
                    }
                    Text(preset.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(Chrome.textPrimary))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                HStack(spacing: 5) {
                    roleChip(role: preset.lead, count: 1)
                    ForEach(Array(workerGroups.enumerated()), id: \.offset) { _, group in
                        roleChip(role: group.role, count: group.count)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(isSelected ? Chrome.accent.withAlphaComponent(0.08)
                                           : (isHovering ? Chrome.hover : Chrome.sidebar)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        Color(isSelected ? Chrome.accent : Chrome.hairline),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { isHovering = $0 }
    }

    private func roleChip(role: TeamKind.Role, count: Int) -> some View {
        let model = role.displayModel(claudeModels: claudeModels, codexModels: codexModels)
        return HStack(spacing: 4) {
            HarnessIcon(kind: role.kind)
                .frame(width: 9.5, height: 9.5)
            Text(count > 1 ? "\(model) ×\(count)" : model)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(Color(HarnessTint.foreground(for: role.kind)))
        .padding(.horizontal, 6)
        .frame(height: 19)
        .background(
            Capsule()
                .fill(Color(HarnessTint.background(for: role.kind)))
        )
    }
}

private struct LayoutGlyph: View {
    let layout: TeamPaneLayout

    var body: some View {
        Group {
            switch layout {
            case .mainLeft:
                HStack(spacing: 1.5) {
                    cell
                    VStack(spacing: 1.5) { cell; cell }
                }
            case .mainTop:
                VStack(spacing: 1.5) {
                    cell
                    HStack(spacing: 1.5) { cell; cell }
                }
            case .columns:
                HStack(spacing: 1.5) { cell; cell; cell }
            case .rows:
                VStack(spacing: 1.5) { cell; cell; cell }
            case .grid:
                VStack(spacing: 1.5) {
                    HStack(spacing: 1.5) { cell; cell }
                    HStack(spacing: 1.5) { cell; cell }
                }
            }
        }
        .frame(width: 14, height: 11)
    }

    private var cell: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(.foreground)
    }
}

private struct ChromeSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color(isEnabled ? Chrome.textPrimary : Chrome.textTertiary))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(configuration.isPressed ? Chrome.selection : Chrome.raised))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
