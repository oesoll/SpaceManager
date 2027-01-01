import SwiftUI

/// 키보드와 마우스가 같은 편집기를 움직인다. 배치만 바뀌고 엔진·이름·모델 필드는 그대로다.
enum TerminalPlacement: CaseIterable {
    case left, right, above, below, tab

    init(_ side: PaneSide) {
        switch side {
        case .left: self = .left
        case .right: self = .right
        case .up: self = .above
        case .down: self = .below
        }
    }

    var side: PaneSide? {
        switch self {
        case .left: .left
        case .right: .right
        case .above: .up
        case .below: .down
        case .tab: nil
        }
    }

    var title: String {
        switch self {
        case .left: "왼쪽"
        case .right: "오른쪽"
        case .above: "위쪽"
        case .below: "아래쪽"
        case .tab: "새 탭"
        }
    }

    var icon: String {
        switch self {
        case .left: "rectangle.lefthalf.inset.filled"
        case .right: "rectangle.righthalf.inset.filled"
        case .above: "rectangle.tophalf.inset.filled"
        case .below: "rectangle.bottomhalf.inset.filled"
        case .tab: "plus.square.on.square"
        }
    }

    var help: String {
        switch self {
        case .right: "오른쪽 (⌘D)"
        case .below: "아래쪽 (⇧⌘D)"
        case .tab: "새 탭 (⌘T)"
        default: title
        }
    }
}

struct PlacementRail: View {
    let selection: TerminalPlacement
    let choose: (TerminalPlacement) -> Void
    @Namespace private var rail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(TerminalPlacement.allCases, id: \.self) { option in
                let selected = selection == option
                Button { choose(option) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.icon)
                            .foregroundStyle(Color(selected ? Chrome.accent : Chrome.textTertiary))
                        Text(option.title).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Color(selected ? Chrome.textPrimary : Chrome.textSecondary))
                    .frame(maxWidth: .infinity, minHeight: 29)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(Chrome.raised))
                                .matchedGeometryEffect(id: "placement", in: rail)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(option.help)
            }
        }
        .padding(3)
        .background(Color(Chrome.sidebar), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 1), value: selection)
    }
}

/// 폼은 새 자리에 붙이되 분할이 좁으면 이웃 쪽으로만 넓힌다. 배경 세션 수와 무관하게 윗변은 고정한다.
struct PickerGeometry: Equatable {
    let frame: CGRect
    let floating: Bool

    init(area: CGSize, slot: CGRect) {
        let inset: CGFloat = 8
        let width = min(426, max(1, area.width - inset * 2))
        let available = max(1, area.height - 2 * inset - BottomNotch.height)
        floating = slot.width < width || slot.height < min(424, available) + BottomNotch.height
        let height = floating ? min(510, available) : max(1, slot.height - 2 * inset - BottomNotch.height)
        let x = min(max(inset, (slot.midX - width / 2).rounded()), area.width - width - inset)
        let y = floating ? min(max(inset, slot.midY - height / 2), available + inset - height)
                         : slot.minY + min(32, max(inset, (slot.height - 440) / 4))
        frame = CGRect(x: x, y: y, width: width, height: min(height, max(1, available + inset - y)))
    }
}

struct PlacementEditor<Content: View>: View {
    let draft: LayoutInteraction.Draft
    let root: LayoutNode
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let slot = draft.preview(in: root).frames(in: bounds, gap: TabPanesView.gap)[draft.paneID] ?? bounds
            let geometry = PickerGeometry(area: proxy.size, slot: slot)
            let rect = geometry.frame
            ZStack(alignment: .topLeading) {
                if draft.placement == .tab {
                    Color.clear.modifier(AreaCardShape())
                        .transition(reduceMotion ? .opacity : .offset(x: 28).combined(with: .opacity))
                }
                ScrollView {
                    content.frame(maxWidth: .infinity, alignment: .topLeading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                            contentHeight = $0
                        }
                }
                .scrollIndicators(.automatic)
                .frame(width: rect.width, height: contentHeight > 0 ? min(rect.height, contentHeight) : rect.height)
                .background(Color(geometry.floating ? Chrome.editor : Chrome.pane))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .shadow(color: .black.opacity(geometry.floating ? 0.24 : 0), radius: 18, y: 6)
                .offset(x: rect.minX, y: rect.minY)
            }
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : LayoutTabView.layoutSpring, value: rect)
        }
    }
}
