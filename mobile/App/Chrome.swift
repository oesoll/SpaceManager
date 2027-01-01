import SwiftUI

// Same roles and sRGB values as the Mac window, including its muted ANSI palette.
extension UIColor {
    static func pair(_ dark: Int, _ light: Int) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
}

enum Chrome {
    static let canvas = Color(uiColor: .pair(0x000000, 0xe8e8e6))
    static let sidebar = Color(uiColor: .pair(0x111113, 0xf5f5f4))
    static let pane = Color(uiColor: .pair(0x1b1c1f, 0xffffff))
    static let selection = Color(uiColor: .pair(0x303034, 0xe4e4e2))
    static let raised = Color(uiColor: .pair(0x303136, 0xf5f5f4))
    static let primary = Color(uiColor: .pair(0xececee, 0x1d1d1f))
    static let secondary = Color(uiColor: .pair(0xa3a3a8, 0x5c5c61))
    static let tertiary = Color(uiColor: .pair(0x898991, 0x707074))
    static let accent = Color(uiColor: .pair(0xf27380, 0xc8485a))
    static let amber = Color(uiColor: .pair(0xd8c08a, 0x93650a))

    static func folder(_ value: String?, selected: Bool) -> Color {
        switch value {
        case "red": Color(uiColor: .pair(0xe5807a, 0xc4483f))
        case "orange": Color(uiColor: .pair(0xe39a63, 0xc06a1f))
        case "yellow": Color(uiColor: .pair(0xd9bd6a, 0xa07d10))
        case "green": Color(uiColor: .pair(0x8cc792, 0x3d8a49))
        case "teal": Color(uiColor: .pair(0x6fc2c4, 0x17848a))
        case "blue": Color(uiColor: .pair(0x7ea6f2, 0x2f6bd6))
        case "purple": Color(uiColor: .pair(0xb79cf0, 0x7a4fc4))
        case "pink": Color(uiColor: .pair(0xe590b8, 0xb84a80))
        default: selected ? primary : secondary
        }
    }
}

struct Activity: View {
    var state: String?
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var spinning = false

    var body: some View {
        Group {
            switch state {
            case "blocked":
                Image(systemName: "exclamationmark.circle.fill").accessibilityLabel("내 차례")
            case "error":
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Chrome.amber)
                    .accessibilityLabel("오류")
            case "working":
                Circle().trim(from: 0.1, to: 0.86).stroke(style: .init(lineWidth: 1.6, lineCap: .round))
                    .frame(width: 11, height: 11)
                    .rotationEffect(.degrees(spinning && !reduce ? 360 : 0))
                    .animation(reduce ? nil : .linear(duration: 1).repeatForever(autoreverses: false), value: spinning)
                    .onAppear { spinning = true }
                    .accessibilityLabel("작업 중")
            default: EmptyView()
            }
        }.font(.caption).foregroundStyle(Chrome.accent)
    }
}

struct IconButton: View {
    let title: String
    let image: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: image).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .buttonStyle(.plain)
    }
}
