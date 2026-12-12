import SwiftUI

extension TeamKind.Role {
    var displayModel: String {
        switch (kind, model) {
        case ("claude", "opus"): return "Opus"
        case ("claude", "sonnet"): return "Sonnet"
        case ("claude", "haiku"): return "Haiku"
        case ("codex", "gpt-6.2-sol"): return "Sol 6.2"
        default: return model
        }
    }

    func displayModel(claudeModels: [AgentModelChoice], codexModels: [AgentModelChoice]) -> String {
        let catalog = kind == "claude" ? claudeModels : ["codex", "freehand"].contains(kind) ? codexModels : []
        if let match = catalog.first(where: { $0.id == model }) { return match.name }
        if let match = Self.agyModels.first(where: { $0.id == model }) { return match.name }
        return displayModel
    }

    var displayEffort: String {
        AgentEffort(rawValue: effort)?.displayName ?? effort
    }

    /// The model, and the effort when the harness has one.
    func summary(claudeModels: [AgentModelChoice], codexModels: [AgentModelChoice]) -> String {
        let model = displayModel(claudeModels: claudeModels, codexModels: codexModels)
        return usesEffort ? "\(model) · \(displayEffort)" : model
    }

    /// Harnesses a team member can run on. agy is only offered here: orch starts it, while sm's single-agent
    /// picker (AgentEngine) launches Claude, Codex and Freehand.
    static let kinds: [(kind: String, title: String, model: String, effort: String)] = [
        ("claude", "Claude", "sonnet", "high"),
        ("codex", "Codex", "gpt-6.2-sol", "high"),
        ("freehand", "Freehand", "gpt-6.2-sol", "high"),
        ("agy", "agy", "gemini-4-carbon-high", ""),
    ]

    /// Limit: a fixed list from `agy models` (12/06). If agy's lineup changes, read `agy models` the way
    /// AgentModelCatalog.codex reads Codex's cache; "직접 입력…" covers any other ID until then.
    static let agyModels: [(id: String, name: String)] = [
        ("gemini-4-carbon-high", "Carbon (High)"), ("gemini-4-carbon-medium", "Carbon (Medium)"),
        ("gemini-4-neon-high", "Neon (High)"), ("gemini-4-neon-xhigh", "Neon (XHigh)"),
        ("gemini-4-hydrogen-high", "Hydrogen (High)"),
    ]
}

struct TeamPresetEditor: View {
    @Binding var draft: TeamPreset
    var claudeModels: [AgentModelChoice] = AgentModelCatalog.claudeFallback()
    var codexModels: [AgentModelChoice] = AgentModelCatalog.codex()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                MemberEditorRow(
                    label: "리드",
                    isLead: true,
                    role: $draft.lead,
                    claudeModels: claudeModels,
                    codexModels: codexModels
                )

                ForEach(Array(draft.workers.enumerated()), id: \.offset) { index, worker in
                    Rectangle()
                        .fill(Color(Chrome.hairline))
                        .frame(height: 1)

                    MemberEditorRow(
                        label: "작업자 \(index + 1)",
                        isLead: false,
                        role: Binding(
                            get: { draft.workers.indices.contains(index) ? draft.workers[index] : worker },
                            set: { if draft.workers.indices.contains(index) { draft.workers[index] = $0 } }
                        ),
                        claudeModels: claudeModels,
                        codexModels: codexModels,
                        onRemove: {
                            if draft.workers.indices.contains(index) {
                                draft.workers.remove(at: index)
                            }
                        }
                    )
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(Chrome.sidebar))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
            )

            Button {
                guard draft.workers.count < TeamPreset.maxWorkers else { return }
                draft.workers.append(.init(kind: "codex", model: "gpt-6.2-sol", effort: "high"))
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("작업자 추가")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Color(draft.workers.count >= TeamPreset.maxWorkers ? Chrome.textTertiary : Chrome.textSecondary))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(Chrome.sidebar))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .disabled(draft.workers.count >= TeamPreset.maxWorkers)
        }
    }
}

private struct MemberEditorRow: View {
    let label: String
    let isLead: Bool
    @Binding var role: TeamKind.Role
    let claudeModels: [AgentModelChoice]
    let codexModels: [AgentModelChoice]
    var onRemove: (() -> Void)? = nil

    @State private var editingCustomModel = false
    @State private var isHoveringRemove = false

    private var modelPresets: [(id: String, name: String)] {
        if role.kind == "agy" { return TeamKind.Role.agyModels }
        if role.kind == "claude" {
            let aliases = [("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
            let discovered = claudeModels.map { ($0.id, $0.name) }
            return deduplicated(aliases + discovered)
        }
        let aliases = [("gpt-6.2-sol", "Sol 6.2")]
        let discovered = codexModels.map { ($0.id, $0.name) }
        return deduplicated(aliases + discovered)
    }

    private var effortChoices: [AgentEffort] {
        let catalog = role.kind == "claude" ? claudeModels : codexModels
        if let match = catalog.first(where: { $0.id == role.model }), !match.efforts.isEmpty {
            return role.kind == "freehand" ? match.efforts.filter { $0 != .ultra } : match.efforts
        }
        return ["codex", "freehand"].contains(role.kind) ? [.low, .medium, .high, .xhigh] : AgentEffort.allCases
    }

    var body: some View {
        HStack(spacing: 8) {
            roleBadge

            Spacer(minLength: 4)

            EditorPillMenu(
                title: TeamKind.Role.kinds.first(where: { $0.kind == role.kind })?.title ?? role.kind,
                iconKind: role.kind
            ) {
                ForEach(TeamKind.Role.kinds, id: \.kind) { option in
                    Button(option.title) {
                        guard role.kind != option.kind else { return }
                        editingCustomModel = false
                        role = .init(kind: option.kind, model: option.model, effort: option.effort)
                    }
                }
            }

            if editingCustomModel {
                HStack(spacing: 4) {
                    TextField("모델 ID", text: $role.model)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(Chrome.textPrimary))
                        .frame(width: 110)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(Chrome.raised))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color(Chrome.accent).opacity(0.6), lineWidth: 1)
                        )
                    Button {
                        editingCustomModel = false
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color(Chrome.textSecondary))
                            .frame(width: 22, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .help("목록에서 고르기")
                }
            } else {
                EditorPillMenu(
                    title: role.displayModel(claudeModels: claudeModels, codexModels: codexModels)
                ) {
                    ForEach(modelPresets, id: \.id) { option in
                        Button(option.name) { role.model = option.id }
                    }
                    Divider()
                    Button("직접 입력…") { editingCustomModel = true }
                }
            }

            if role.usesEffort {
                EditorPillMenu(title: role.displayEffort) {
                    ForEach(effortChoices) { level in
                        Button(level.displayName) { role.effort = level.rawValue }
                    }
                }
            }

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color(isHoveringRemove ? Chrome.textPrimary : Chrome.textTertiary))
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(isHoveringRemove ? Chrome.hover : .clear))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleStyle())
                .onHover { isHoveringRemove = $0 }
                .help("\(label) 제거")
                .accessibilityLabel("\(label) 제거")
            } else {
                Color.clear.frame(width: 22, height: 22)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var roleBadge: some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color(isLead ? Chrome.accent : Chrome.textSecondary))
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(
                Capsule()
                    .fill(Color(isLead ? Chrome.accent.withAlphaComponent(0.14) : Chrome.badgeFill))
            )
    }

    private func deduplicated(_ items: [(id: String, name: String)]) -> [(id: String, name: String)] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }
}

private struct EditorPillMenu<Content: View>: View {
    let title: String
    var iconKind: String? = nil
    @ViewBuilder let content: Content
    @State private var isHovering = false

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 5) {
                if let iconKind {
                    HarnessIcon(kind: iconKind)
                        .foregroundStyle(Color(HarnessTint.foreground(for: iconKind)))
                        .frame(width: 11, height: 11)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(Chrome.textPrimary))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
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

struct TeamPresetLayoutPreview: View {
    let preset: TeamPreset
    var claudeModels: [AgentModelChoice] = AgentModelCatalog.claudeFallback()
    var codexModels: [AgentModelChoice] = AgentModelCatalog.codex()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let seats = Array(0...preset.workers.count)
        preview(seats)
            .padding(6)
            .frame(height: 120)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(Chrome.canvas))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(Chrome.hairline), lineWidth: 1)
            )
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1.0), value: preset)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("배치 미리 보기: \(preset.layout.title), 리드 1명, 작업자 \(preset.workers.count)명")
    }

    @ViewBuilder
    private func preview(_ seats: [Int]) -> some View {
        if seats.count == 1 {
            tile(0)
        } else {
            switch preset.layout {
            case .mainLeft:
                HStack(spacing: 5) { tile(0); stack(Array(seats.dropFirst())) }
            case .mainTop:
                VStack(spacing: 5) { tile(0); row(Array(seats.dropFirst())) }
            case .columns: row(seats)
            case .rows: stack(seats)
            case .grid:
                let columns = Int(Double(seats.count).squareRoot().rounded(.up))
                VStack(spacing: 5) {
                    ForEach(Array(stride(from: 0, to: seats.count, by: columns)), id: \.self) { start in
                        row(Array(seats[start..<min(start + columns, seats.count)]))
                    }
                }
            }
        }
    }

    private func row(_ seats: [Int]) -> some View {
        HStack(spacing: 5) { ForEach(seats, id: \.self, content: tile) }
    }

    private func stack(_ seats: [Int]) -> some View {
        VStack(spacing: 5) { ForEach(seats, id: \.self, content: tile) }
    }

    private func tile(_ seat: Int) -> some View {
        let isLead = seat == 0
        let role = isLead ? preset.lead : preset.workers[seat - 1]
        let modelLabel = role.summary(claudeModels: claudeModels, codexModels: codexModels)
        return VStack(spacing: 3) {
            HStack(spacing: 4) {
                HarnessIcon(kind: role.kind)
                    .foregroundStyle(Color(HarnessTint.foreground(for: role.kind)))
                    .frame(width: 10, height: 10)
                Text(isLead ? "리드" : "작업자 \(seat)")
                    .font(.system(size: 11, weight: isLead ? .semibold : .medium))
                    .foregroundStyle(Color(isLead ? Chrome.textPrimary : Chrome.textSecondary))
                    .lineLimit(1)
            }
            Text(modelLabel)
                .font(.system(size: 10))
                .foregroundStyle(Color(Chrome.textTertiary))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(Chrome.pane))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    Color(isLead ? Chrome.accent.withAlphaComponent(0.65) : Chrome.hairline),
                    lineWidth: 1
                )
        )
    }
}
