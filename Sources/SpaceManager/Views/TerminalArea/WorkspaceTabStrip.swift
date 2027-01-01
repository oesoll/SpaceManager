import SwiftUI
import UniformTypeIdentifiers

/// 정결은 작업면 위에, 기존 배치는 아래 왼쪽 노치 안에 같은 탭 막대를 놓는다.
///
/// herdr의 탭 막대(client/shell/tabs.rs)를 sm의 말로 옮겼다: 한 줄의 칩, 이름 양옆 여백, 칩 사이 한 칸,
/// 끝에 `+`, 끌어서 순서 바꾸기, 넘치면 옆으로 민다. herdr는 활성 탭을 강조색으로 꽉 채우지만, sm은 분홍을
/// 포커스 테두리와 상태 표시에 쓰고 있어 같은 분홍을 넓게 깔면 둘이 다툰다. 그래서 활성 탭은 옅은 분홍 면과
/// 진한 글자로만 가른다. 탭을 바꾸면 그 면이 페이드로 옮겨 간다(렌더 서버에서, `FadingFill`). herdr처럼 확대 중인 탭은 이름 뒤에 Z를 붙이고,
/// sm은 사이드바에서 탭을 뺐으므로 그 안에서 가장 급한 상태를 칩 왼쪽에 작게 단다.
struct WorkspaceTabStrip: View {
    struct Item: Identifiable, Equatable {
        let id: String
        let name: String
        let isActive: Bool
        var attention: AgentAttention?
        var isZoomed = false
        var isPending = false
        var canClose = true
        var endsShell = false
        /// 이 탭 패널들의 노치 알림 id. 패널이 하나뿐인 탭은 이름표(와 그 ×)가 없어서 칩 메뉴로 지운다.
        var notices: [String] = []
        /// 패널이 하나뿐인 탭을 Fine으로 옮길 수 있는가(이름표 메뉴가 없는 탭).
        var canMoveToFine = false
    }

    let items: [Item]
    let onSelect: (String) -> Void
    var onClose: ((String) -> Void)?
    var onRename: ((String, String) -> Void)?
    var onMove: ((String, Int) -> Void)?
    var onMoveToFine: ((String) -> Void)?
    let onAddPane: () -> Void
    let onNewPresetTab: () -> Void
    var onNewTab: (() -> Void)?
    var addDrag: PaneDragHandlers?
    var isAddingPane = false
    var canAddPane = true
    var canOpenPresetTab = true
    /// 칩이 이보다 길면 옆으로 민다. 노치는 칩만큼만 넓어진다(`BottomNotch`).
    var maxWidth: CGFloat = .infinity

    @State private var dragging: String?
    @State private var contentWidth: CGFloat = 0
    @State private var dropIndex: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 24

    var body: some View {
        HStack(spacing: 4) {
            tabList
            // 탭이 넘쳐도 새 자리 버튼은 스크롤 밖에 남겨 둔다.
            HStack(spacing: 2) {
                AddTerminalChip(onAddPane: onAddPane,
                                onNewPresetTab: canOpenPresetTab ? onNewPresetTab : nil,
                                addDrag: addDrag, isAddingPane: isAddingPane)
                if let onNewTab {
                    NewTabChip(picking: items.last?.isPending == true, action: onNewTab)
                        .paneDropFrame(PaneDropGeometry.newTab)
                }
            }
            .disabled(!canAddPane)
        }
        .frame(height: Self.height)
    }

    private var tabList: some View {
        let reserved: CGFloat = onNewTab == nil ? 28 : 54
        return ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 0) {
                            if dropIndex == index && dragging != nil && dragging != item.id {
                                DropMarker()
                            }
                            TabChip(item: item,
                                    onSelect: { onSelect(item.id) },
                                    onClose: item.canClose ? onClose.map { close in { close(item.id) } } : nil,
                                    onRename: item.isPending ? nil : onRename.map { rename in { rename(item.id, $0) } },
                                    onMoveToFine: item.canMoveToFine ? onMoveToFine.map { move in { move(item.id) } } : nil)
                                .paneDropFrame(item.id)
                                .id(item.id)
                                .onDrag {
                                    if item.isPending { return NSItemProvider() }
                                    dragging = item.id
                                    return NSItemProvider(object: ("sm-tab:" + item.id) as NSString)
                                }
                                .onDrop(of: [UTType.text], delegate: ChipDrop(index: index, dragging: $dragging,
                                                                               dropIndex: $dropIndex) { from in
                                    if !item.isPending { onMove?(from, index) }
                                })
                        }
                    }
                }
                .padding(.horizontal, 2)
                // 탭이 생기고 닫히고 자리를 바꾸면 이웃 칩이 미끄러져 자리를 내준다(튀지 않는 스프링).
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 1.0), value: items.map(\.id))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if reduceMotion { contentWidth = width } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 1.0)) { contentWidth = width }
                    }
                }
            }
            .frame(width: contentWidth > 0 ? min(contentWidth, max(0, maxWidth - reserved)) : nil)
            .paneDropFrame(PaneDropGeometry.strip)
            .onChange(of: items.first(where: \.isActive)?.id) { _, active in
                // herdr처럼 활성 탭이 보이게 민다.
                if let active { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { scroller.scrollTo(active, anchor: .center) } }
            }
        }
        .frame(height: Self.height)
    }
}

private struct NewTabChip: View {
    let picking: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: picking ? "xmark" : "plus.square.on.square")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(picking ? Chrome.accent : hovering ? Chrome.textPrimary : Chrome.textTertiary))
                .frame(width: 24, height: WorkspaceTabStrip.height - 2)
                .background(Color(picking ? Chrome.accent.withAlphaComponent(0.14) : hovering ? Chrome.hover : .clear),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && enabled }
        .accessibilityLabel(picking ? "새 탭 추가 닫기" : "새 탭")
        .help(picking ? "새 탭 추가 닫기 (Esc)" : "새 탭 (⌘T)")
    }
}

private struct TabChip: View {
    let item: WorkspaceTabStrip.Item
    let onSelect: () -> Void
    let onClose: (() -> Void)?
    let onRename: ((String) -> Void)?
    var onMoveToFine: (() -> Void)?
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 5) {
                if let attention = item.attention, attention >= .working {
                    AgentStateMark(attention: attention)
                }
                Text(item.isZoomed ? item.name + " Z" : item.name)
                    .font(.system(size: 11.5, weight: item.isActive ? .semibold : .regular))
                    .foregroundStyle(Color(item.isActive ? Chrome.textPrimary : Chrome.textSecondary))
                    .italic(item.isPending)
                    .lineLimit(1)
            }
            .padding(.leading, 10)
            .padding(.trailing, item.isActive && onClose != nil ? 24 : 10)
            .frame(height: WorkspaceTabStrip.height - 2)
            .background {
                // 활성 면은 렌더 서버에서 페이드한다 — 탭을 바꾸는 순간은 메인 스레드가 새 배치를 그리느라
                // 바빠서, SwiftUI 페이드는 몇 장면으로 끊겼다(SEOL 10/31). 호버 면은 페이드 없이 바로 바뀐다.
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(isHovering && !item.isActive ? Chrome.hover : .clear))
                    FadingFill(isOn: item.isActive, color: Chrome.accent.withAlphaComponent(0.16))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 닫기 영역은 항상 확보해서 포인터가 들어와도 옆 탭의 위치는 바뀌지 않는다.
        .overlay(alignment: .trailing) {
            if item.isActive, let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(isHovering ? Chrome.textPrimary : Chrome.textTertiary))
                        .frame(width: 21, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("탭 닫기")
                .help(item.endsShell ? "탭 닫기 · 셸 종료 확인" : "탭 닫기 · 에이전트는 계속 실행")
            }
        }
        .onHover { isHovering = $0 }
        // 한 번 누르면 바로 고른다. 두 번 누르기는 나란히(simultaneous) 받아 첫 클릭을 지연시키지 않는다.
        .simultaneousGesture(TapGesture(count: 2).onEnded { rename() })
        .contextMenu {
            if !item.notices.isEmpty {
                Button("알림 지우기") { MainActor.assumeIsolated { item.notices.forEach(NotchOwner.shared.dismiss) } }
                Divider()
            }
            if onRename != nil { Button("이름 바꾸기…", action: rename) }
            if let onMoveToFine { Button("Fine으로 옮기기", action: onMoveToFine) }
            if let onClose {
                Divider()
                Button("탭 닫기", action: onClose)
            }
        }
        .help(onClose != nil && !item.endsShell ? "\(item.name) · 닫아도 세션은 뒤에서 계속 돈다" : item.name)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.name)
        .accessibilityValue(item.isActive ? "Selected" : "")
        .accessibilityAddTraits(.isButton)
    }

    private func rename() {
        guard let onRename else { return }
        let alert = NSAlert()
        alert.messageText = "탭 이름"
        alert.addButton(withTitle: "저장")
        alert.addButton(withTitle: "취소")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
        input.stringValue = item.name
        alert.accessoryView = input
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = input.stringValue.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, name != item.name { onRename(name) }
    }
}

private struct AddTerminalChip: View {
    let onAddPane: () -> Void
    let onNewPresetTab: (() -> Void)?
    var addDrag: PaneDragHandlers?
    var isAddingPane = false
    @State private var isHovering = false
    @State private var isPressed = false
    @State private var isHolding = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var helpText: String {
        guard isEnabled else { return "프리셋용 탭을 여는 중이거나 편집 중입니다" }
        if isAddingPane { return "패널 추가 닫기" }
        return onNewPresetTab == nil ? "패널 추가" : "패널로 끌어 위치 선택 · 길게 누르면 팀 프리셋"
    }

    private var fillColor: NSColor {
        if isPressed && isEnabled { return Chrome.selection }
        if isAddingPane { return Chrome.accent.withAlphaComponent(0.14) }
        if isHovering && isEnabled { return Chrome.hover }
        return .clear
    }

    private var iconColor: NSColor {
        if (isHolding || isAddingPane) && isEnabled { return Chrome.accent }
        if (isHovering || isPressed) && isEnabled { return Chrome.textPrimary }
        return Chrome.textTertiary
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(fillColor))
            if onNewPresetTab != nil {
                if reduceMotion {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(Chrome.accent).opacity(isHolding ? 0.9 : 0), lineWidth: 1.5)
                        .animation(.easeOut(duration: 0.14), value: isHolding)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .trim(from: 0, to: isHolding ? 1 : 0)
                        .stroke(Color(Chrome.accent), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .padding(0.75)
                        .animation(isHolding ? .linear(duration: 0.34) : .spring(response: 0.22, dampingFraction: 1.0),
                                   value: isHolding)
                }
            }
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(iconColor).opacity(isEnabled ? 1 : 0.5))
                .rotationEffect(.degrees(isAddingPane ? 45 : 0))
                .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 1.0),
                           value: isAddingPane)
        }
        .frame(width: 24, height: WorkspaceTabStrip.height - 2)
        .scaleEffect(isPressed && !reduceMotion ? 0.92 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 1.0), value: isPressed)
        .contentShape(Rectangle())
        .overlay {
            PressHoldInteraction(
                isEnabled: isEnabled,
                accessibilityLabel: isAddingPane ? "패널 추가 닫기" : "패널 추가",
                toolTip: helpText,
                onPressedChanged: { isPressed = $0 },
                onHoldingChanged: { isHolding = $0 },
                onHoverChanged: { isHovering = $0 },
                onTap: onAddPane,
                onHold: onNewPresetTab,
                drag: addDrag
            )
        }
        .help(helpText)
        .accessibilityActions {
            if let onNewPresetTab, isEnabled { Button("프리셋용 새 탭", action: onNewPresetTab) }
        }
    }
}

/// 끌어 놓을 자리. herdr와 같이 강조색 세로선 하나.
private struct DropMarker: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Color(Chrome.accent))
            .frame(width: 2, height: WorkspaceTabStrip.height - 6)
            .padding(.trailing, 2)
    }
}

private struct ChipDrop: DropDelegate {
    let index: Int
    @Binding var dragging: String?
    @Binding var dropIndex: Int?
    let move: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }
    func dropEntered(info: DropInfo) { if dragging != nil { dropIndex = index } }
    func dropExited(info: DropInfo) { if dropIndex == index { dropIndex = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        dragging != nil ? DropProposal(operation: .move) : DropProposal(operation: .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil; dropIndex = nil }
        guard let from = dragging else { return false }
        move(from)
        return true
    }
}
