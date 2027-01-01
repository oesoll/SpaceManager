import SwiftUI

enum WindowLayoutStyle: String, CaseIterable {
    case top, classic

    static let preference = "windowLayoutStyle"
    static let initial = Self.top
    static let titleInset: CGFloat = 14
    static let lightsWidth: CGFloat = 54

    static let headerHeight = WorkspaceTabStrip.height + 2 * ContentView.cardGap

    var tabRowHeight: CGFloat { self == .top ? Self.headerHeight : 0 }

    // 하단 탭에서는 터미널이 창 맨 위까지 오므로 신호등 오른쪽에 카드 간격을 남긴다.
    var compactSidebarWidth: CGFloat {
        self == .top ? Sidebar.compactWidth : max(Sidebar.compactWidth, Self.titleInset + Self.lightsWidth)
    }

    var name: String { self == .top ? "정결" : "기존" }
    var detail: String { self == .top ? "상단 탭" : "하단 탭" }
}

struct WindowLayoutSettings: View {
    @AppStorage(WindowLayoutStyle.preference) private var style = WindowLayoutStyle.initial

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("창 배치").font(.headline)
            HStack(spacing: 16) {
                ForEach(WindowLayoutStyle.allCases, id: \.self) { option in
                    Button { style = option } label: {
                        VStack(spacing: 7) {
                            thumbnail(option)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(style == option ? Color(Chrome.accent) : Color(Chrome.hairline),
                                                      lineWidth: style == option ? 2 : 1)
                                }
                            HStack(spacing: 5) {
                                Image(systemName: style == option ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(style == option ? Color(Chrome.accent) : .secondary)
                                Text(option.name).fontWeight(.medium)
                            }
                            Text(option.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(option.name), \(option.detail)")
                    .accessibilityAddTraits(style == option ? .isSelected : [])
                }
            }
            Text("모든 창에 바로 적용됩니다.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
        .fixedSize()
    }

    private func thumbnail(_ option: WindowLayoutStyle) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 4, height: 4) }
                }
                .foregroundStyle(Color(Chrome.textSecondary))
                ForEach(0..<3, id: \.self) { i in
                    Capsule().fill(Color(i == 0 ? Chrome.textSecondary : Chrome.selection))
                        .frame(width: 21, height: 3)
                }
                Spacer()
            }
            .padding(6)
            .background(Color(Chrome.sidebar), in: RoundedRectangle(cornerRadius: 5))
            ZStack(alignment: option == .top ? .topLeading : .bottomLeading) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(Chrome.pane))
                    .padding(.top, option == .top ? 13 : 0)
                HStack(spacing: 4) {
                    Capsule().fill(Color(Chrome.accent)).frame(width: 20, height: 5)
                    Capsule().fill(Color(Chrome.textTertiary)).frame(width: 15, height: 5)
                }
                .padding(4)
                .background(Color(Chrome.canvas), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(7)
        .frame(width: 160, height: 96)
        .background(Color(Chrome.canvas), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .accessibilityHidden(true)
    }
}
