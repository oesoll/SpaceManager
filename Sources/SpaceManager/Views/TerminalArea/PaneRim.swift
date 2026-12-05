import SwiftUI
import AppKit

/// 패널 카드의 테두리. 평소에는 머리카락 선, 포커스된 패널은 옅은 분홍 위로 빛 한 줄기가 천천히 돈다
/// (SEOL 10/31: "그라데이션으로 색 테두리가 윙윙 돌도록, 몰입이 될 정도로만"). 포커스가 바뀌면
/// 현재 밝기에서 짧게 페이드한다. 입력 자체는 페이드가 끝날 때까지 기다리지 않는다.
///
/// 도는 그라데이션은 카드만 한 층이라 창 서버가 매 프레임 카드 전체를 다시 합성한다. 120Hz로 두 창이
/// 돌자 WindowServer가 35% 안팎을 계속 썼다(10/31 실측). 그래서 회전만 초당 30번으로 묶고(20번은
/// 빛줄기가 끊겨 보였다), 지금 앞에 있는 창의 포커스된 카드만 돌린다. 동작 줄이기를 켜면 회전하지 않는다.
struct PaneRim: View {
    let isFocused: Bool
    var radius: CGFloat = TabPanesView.radius
    /// 아래 노치에 파낸 자리(카드 좌표). 테두리가 그 윤곽을 따른다.
    var cuts: CardCuts = .none
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // 머리카락 선은 SwiftUI가 그린다 — 노치 폭이 바뀔 때 카드 클립과 같은 스프링으로 따라가게(AppKit 층은
            // 애니메이션 중간 값을 받지 못해 툭 바뀌었다). 포커스된 카드에서는 빛에 자리를 내준다.
            NotchedCardShape(cuts: cuts, radius: radius, inset: 0.5)
                .stroke(Color(Chrome.hairline), lineWidth: 1)
                .opacity(isFocused ? 0 : 1)
                .animation(.easeOut(duration: isFocused ? PaneRimView.fadeIn : PaneRimView.fadeOut), value: isFocused)
            RimRepresentable(isFocused: isFocused, radius: radius, cuts: cuts, moves: !reduceMotion)
        }
        .allowsHitTesting(false)
    }
}

private struct RimRepresentable: NSViewRepresentable {
    let isFocused: Bool
    let radius: CGFloat
    let cuts: CardCuts
    let moves: Bool

    func makeNSView(context: Context) -> PaneRimView {
        let view = PaneRimView()
        view.radius = radius
        view.cuts = cuts
        view.moves = moves
        view.setFocused(isFocused, animated: false)
        return view
    }

    func updateNSView(_ view: PaneRimView, context: Context) {
        view.radius = radius
        view.cuts = cuts
        view.moves = moves
        view.setFocused(isFocused)
    }
}

final class PaneRimView: NSView {
    var radius: CGFloat = 12 { didSet { if radius != oldValue { needsLayout = true } } }
    var cuts: CardCuts = .none { didSet { if cuts != oldValue { needsLayout = true } } }
    var moves = true { didSet { if moves != oldValue { refreshSpin() } } }
    private(set) var isFocused = false

    private let hairline = CAShapeLayer()
    private let glow = CALayer()
    private let gradient = CAGradientLayer()
    private let ring = CAShapeLayer()

    /// 한 바퀴. 눈에 걸리지 않고 곁눈에 흐름만 느껴질 만큼 느리게.
    static let period: CFTimeInterval = 8
    static let lineWidth: CGFloat = 1.5
    static let fadeIn: CFTimeInterval = 0.12
    static let fadeOut: CFTimeInterval = 0.15

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 머리카락 선은 PaneRim(SwiftUI)이 그린다. 이 층은 남겨 두되 그리지 않는다.
        hairline.isHidden = true
        layer?.addSublayer(hairline)
        layer?.addSublayer(glow)
        hairline.fillColor = nil
        hairline.lineWidth = 1
        glow.addSublayer(gradient)
        glow.mask = ring
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        ring.fillColor = nil
        ring.strokeColor = NSColor.black.cgColor
        ring.lineWidth = Self.lineWidth
        // 크기·경로가 바뀔 때 CA가 멋대로 애니메이션하지 않게(창 크기를 바꿀 때 테두리가 늦게 따라온다).
        let still: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(),
                                         "frame": NSNull(), "opacity": NSNull(), "transform": NSNull()]
        for layer in [hairline, glow, gradient, ring] as [CALayer] { layer.actions = still }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairline.frame = bounds
        hairline.path = outline(inset: 0.5)
        glow.frame = bounds
        // 대각선만큼 큰 정사각형 위에 그라데이션을 깔아, 돌려도 모서리가 비지 않게 한다.
        let side = hypot(bounds.width, bounds.height)
        gradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        gradient.position = CGPoint(x: bounds.midX, y: bounds.midY)
        ring.frame = bounds
        // 포커스 빛은 노치를 따라 꺾지 않는다 — 둥근 사각형 그대로 두고, 노치 자리는 바탕색 면이 위에서 덮는다
        // (SEOL 11/15: 노치 윤곽을 따라 도는 빛이 이상하다). 머리카락 선만 노치를 따라 카드 윤곽을 맺는다.
        ring.path = CGPath(roundedRect: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2),
                           cornerWidth: max(0, radius - Self.lineWidth / 2), cornerHeight: max(0, radius - Self.lineWidth / 2),
                           transform: nil)
        CATransaction.commit()
    }

    /// 카드 윤곽. 윤곽 계산은 아래로 y가 커지는 좌표라, 뒤집히지 않은 이 뷰(아래가 0)에 맞게 뒤집는다.
    private func outline(inset: CGFloat) -> CGPath {
        let path = CardOutline.path(in: bounds, cuts: cuts, radius: radius, inset: inset)
        guard !isFlipped else { return path }
        var flip = CGAffineTransform(translationX: 0, y: bounds.height).scaledBy(x: 1, y: -1)
        return path.copy(using: &flip) ?? path
    }

    /// 동적 색은 CALayer에 넘길 때 고정되므로 외형이 바뀔 때마다 다시 푼다.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            hairline.strokeColor = Chrome.hairline.cgColor
            let accent = Chrome.accent
            // 바탕은 옅은 분홍(예전 테두리보다 한참 낮다), 한 군데만 밝아지는 빛 한 줄기.
            let base = accent.withAlphaComponent(0.32).cgColor
            let shine = accent.withAlphaComponent(0.95).cgColor
            let soft = accent.withAlphaComponent(0.55).cgColor
            gradient.colors = [base, base, soft, shine, soft, base, base]
            gradient.locations = [0, 0.55, 0.68, 0.75, 0.82, 0.95, 1]
        }
    }

    func setFocused(_ focused: Bool, animated: Bool = true) {
        guard focused != isFocused || glow.opacity != (focused ? 1 : 0) else { return }
        isFocused = focused
        let target: Float = focused ? 1 : 0
        let from = glow.presentation()?.opacity ?? glow.opacity
        glow.removeAnimation(forKey: "fade")
        glow.opacity = target
        if animated, window != nil, from != target {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = target
            fade.duration = (focused ? Self.fadeIn : Self.fadeOut) * Double(abs(target - from))
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            glow.add(fade, forKey: "fade")
        }
        refreshSpin()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeEffectiveAppearance()
        observeWindow()
        // 창에서 떨어지면 CA가 애니메이션을 지우므로 붙을 때마다 다시 건다.
        gradient.removeAnimation(forKey: "spin")
        refreshSpin()
    }

    private var windowObservers: [NSObjectProtocol] = []

    /// 포커스가 없거나, 이 창이 앞에 있지 않으면(다른 창·다른 앱을 보는 중) 멈춘다 — 보지 않는 곳에서
    /// 창 서버를 쓰지 않게. 멈출 때는 그 자리에 세우고 다시 돌 때는 거기서 잇는다.
    private func refreshSpin() {
        let running = gradient.animation(forKey: "spin") != nil
        let shouldRun = isFocused && moves && window?.isKeyWindow == true && NSApp.isActive
        guard running != shouldRun else { return }
        let angle = (gradient.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double)
            ?? (gradient.value(forKeyPath: "transform.rotation.z") as? Double) ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.removeAnimation(forKey: "spin")
        gradient.setValue(angle, forKeyPath: "transform.rotation.z")
        CATransaction.commit()
        guard shouldRun else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = angle
        spin.toValue = angle - 2 * Double.pi
        spin.duration = Self.period
        spin.repeatCount = .infinity
        // 20은 빛줄기가 끊겨 보였다(SEOL 10/31). 30이면 매끄럽고, 120Hz의 4분의 1이다.
        spin.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        gradient.add(spin, forKey: "spin")
    }

    private func observeWindow() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                self?.refreshSpin()
            })
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            windowObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshSpin()
            })
        }
    }

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }
}

/// 켜고 끌 때 렌더 서버에서 페이드하는 둥근 면. 탭 칩의 활성 표시처럼, 바뀌는 순간 메인 스레드가
/// 바쁜 자리에 쓴다(탭을 바꾸면 패널 배치 전체를 다시 그린다). 이유는 `PaneRim`과 같다.
struct FadingFill: NSViewRepresentable {
    let isOn: Bool
    let color: NSColor
    var radius: CGFloat = 6

    func makeNSView(context: Context) -> FadingFillView {
        let view = FadingFillView()
        view.configure(color: color, radius: radius)
        view.set(isOn, animated: false)
        return view
    }

    func updateNSView(_ view: FadingFillView, context: Context) {
        view.configure(color: color, radius: radius)
        view.set(isOn, animated: true)
    }
}

final class FadingFillView: NSView {
    private let fill = CALayer()
    private var color: NSColor = .clear
    private var isOn = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(fill)
        fill.cornerCurve = .continuous
        fill.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull(),
                        "backgroundColor": NSNull(), "cornerRadius": NSNull()]
        fill.opacity = 0
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        fill.frame = bounds
    }

    func configure(color: NSColor, radius: CGFloat) {
        fill.cornerRadius = radius
        guard color != self.color else { return }
        self.color = color
        resolveColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolveColor()
    }

    private func resolveColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { fill.backgroundColor = color.cgColor }
    }

    func set(_ on: Bool, animated: Bool) {
        guard on != isOn || fill.opacity != (on ? 1 : 0) else { return }
        isOn = on
        let target: Float = on ? 1 : 0
        let from = fill.presentation()?.opacity ?? fill.opacity
        fill.removeAnimation(forKey: "fade")
        fill.opacity = target
        guard animated, window != nil, from != target else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = target
        fade.duration = (on ? 0.18 : 0.24) * Double(abs(target - from))
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fill.add(fade, forKey: "fade")
    }
}
