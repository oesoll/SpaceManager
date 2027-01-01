import SwiftUI
import AppKit

/// 패널 카드의 치수. 사이드바 카드와 같은 간격·라운딩으로 바탕 위에 선다(herdr의 `pane_gaps`를 sm의 카드 말로).
enum TabPanesView {
    static let gap = ContentView.cardGap
    static let radius = ContentView.cardRadius
    static let space = "TabPanes"
}

/// 같은 카드에 잠깐 머문 경우에만 입력 대상을 바꾼다. 지나가거나 카드가 숨으면 취소한다.
final class PaneHoverIntent {
    private var pending: DispatchWorkItem?

    func update(inside: Bool, focus: (() -> Void)?) {
        cancel()
        guard inside, let focus else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            focus()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25), execute: work)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

/// 패널 하나 = 카드 하나. 터미널이 카드 위 끝까지 차고, 이름표는 우상단에 떠 있는 작은 캡슐이다(SEOL 11/15).
/// 예전에는 카드 윗머리 한 줄을 이름표가 통째로 썼다.
///
/// 끌면 원래 패널은 흐려지고 놓을 자리가 포인터를 따라간다. 다른 패널의 가장자리 쪽에
/// 놓으면 그쪽에 붙고(`sm move --beside`, 맥·윈도우의 창 붙이기처럼 놓일 자리가 미리 보인다), 가운데에 놓으면 두
/// 패널이 자리를 바꾸고(`sm swap`), 빈 데서 놓으면 제자리로 돌아간다. 몇 pt 움직이기 전에는 끌기로 보지 않는다 —
/// 캡슐을 눌러 포커스만 옮기려던 손이 카드를 흔들지 않게.
private struct PaneCard: View {
    @ObservedObject var session: TerminalSession
    let badge: PaneBadge
    let isFocused: Bool
    let isZoomed: Bool
    let onFocus: () -> Void
    let onClose: (() -> Void)?
    let onZoom: () -> Void
    var onSplit: ((PaneAxis) -> Void)?
    /// 패널이 하나뿐인 탭은 이름표 없이 그린다 — 지금까지의 터미널 카드와 똑같다.
    var showsLegend = true
    /// 이름표 오른쪽 끝의 글자 버튼 하나(예: tmux에 남은 에이전트 옮기기).
    var legendAction: LegendAction?
    /// 이름표 메뉴의 "Fine으로 옮기기". 세션을 보이는 패널에만.
    var onMoveToFine: (() -> Void)?
    /// 포인터가 머물렀을 때 부른다. nil이면 호버로 포커스를 옮기지 않는다(고르는 상자가 떠 있을 때 등).
    var onHoverFocus: (() -> Void)?
    /// 아래 노치에 파낸 자리(카드 좌표).
    var cuts: CardCuts = .none
    /// 끌어서 자리 바꾸기. nil이면 끌 수 없다(패널이 하나뿐인 탭).
    var drag: PaneDragHandlers?
    /// 들려서 끌리는 중이다.
    var isLifted = false
    @State private var legendHovered = false
    @Environment(\.paneShown) private var paneShown
    @State private var hoverIntent = PaneHoverIntent()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let grabHeight: CGFloat = 8

    var body: some View {
        AgentTerminalView(session: session)
            .padding(EdgeInsets(top: 6, leading: 12, bottom: 4, trailing: 4))
            .background(Color(Chrome.pane))
            .clipShape(NotchedCardShape(cuts: cuts, radius: TabPanesView.radius))
            .overlay {
                if paneShown && showsLegend {
                    PaneRim(isFocused: isFocused).transition(.identity)
                }
            }
            .overlay(alignment: .top) {
                // 윗가장자리 손잡이. 터미널 첫 줄을 거의 가리지 않을 만큼만 얇다.
                if let drag {
                    PaneGrab(handlers: drag, onClick: onFocus, menu: menuItems)
                        .frame(height: Self.grabHeight)
                        .help("다른 패널이나 탭으로 끌어 이동 · ⌥⌘를 누르면 패널 어디서나 끌 수 있습니다")
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsLegend && paneShown {
                    legend
                        .padding(.top, 6)
                        .padding(.trailing, 8)
                } else if onSplit != nil && paneShown {
                    PaneGrab(handlers: nil, onClick: onFocus, menu: menuItems, rightClickOnly: true)
                        .frame(width: 44, height: 24)
                }
            }
            .opacity(isLifted ? 0.48 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isLifted)
            // 포인터가 잠깐 머물면 그 패널로 포커스가 옮겨 간다(SEOL 10/31). 지나가기만 하면 옮기지 않는다 —
            // 여러 패널을 가로질러 갈 때마다 키 입력 대상이 바뀌면 오히려 헷갈린다.
            .onHover { hoverIntent.update(inside: $0 && paneShown && NSEvent.pressedMouseButtons == 0,
                                              focus: onHoverFocus) }
            .onChange(of: paneShown) { _, shown in
                if !shown { hoverIntent.cancel(); legendHovered = false }
            }
            .onChange(of: onHoverFocus != nil) { _, enabled in if !enabled { hoverIntent.cancel() } }
            .onDisappear { hoverIntent.cancel() }
    }

    /// 이름표·손잡이의 우클릭 메뉴.
    private var menuItems: [PaneGrab.MenuItem] {
        var items = [PaneGrab.MenuItem(title: isZoomed ? "확대 끝내기" : "이 패널 확대", run: onZoom)]
        if let onSplit {
            items.append(.init(title: "스플릿 뷰: 오른쪽…", run: { onSplit(.horizontal) }, separatorBefore: true))
            items.append(.init(title: "스플릿 뷰: 아래쪽…", run: { onSplit(.vertical) }))
        }
        if let onMoveToFine { items.append(.init(title: "Fine으로 옮기기", run: onMoveToFine)) }
        if let onClose { items.append(.init(title: "패널 닫기", run: onClose, separatorBefore: true)) }
        return items
    }

    private var legend: some View {
        HStack(spacing: 5) {
            // 왼쪽으로만 펼쳐야 잡으려던 이름표가 손 아래에서 움직이지 않는다.
            if legendHovered && !isLifted, let onSplit, let onClose {
                HStack(spacing: 1) {
                    PaneTool(icon: "xmark", title: "패널 닫기 (⌘W)", action: onClose)
                    PaneTool(icon: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                             title: isZoomed ? "확대 끝내기" : "확대 (⇧⌘↩)", action: onZoom)
                    PaneTool(icon: TerminalPlacement.right.icon, title: "오른쪽에 추가 (⌘D)") { onSplit(.horizontal) }
                    PaneTool(icon: TerminalPlacement.below.icon, title: "아래쪽에 추가 (⇧⌘D)") { onSplit(.vertical) }
                    Divider().frame(height: 11).padding(.leading, 2)
                }
                .transition(.opacity)
            }
            PaneLegend(badge: badge, isFocused: isFocused, isZoomed: isZoomed, action: legendAction,
                       grab: PaneGrab(handlers: drag, onClick: onFocus, menu: menuItems))
        }
            .padding(.horizontal, 8)
            .frame(height: PaneLegend.capsuleHeight)
            // 떠 있는 층: 아래 글자가 비치되 이름은 읽히게 반투명 재질과 작은 그림자를 쓴다.
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .contentShape(Capsule())
            .onHover { legendHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: legendHovered)
    }
}

private struct PaneTool: View {
    let icon: String
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color(hovered ? Chrome.textPrimary : Chrome.textSecondary))
                .frame(width: 20, height: 18)
                .background(Color(hovered ? Chrome.selection : .clear), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .help(title)
    }
}

/// 끌어서 자리 바꾸기. 좌표는 창 내용(위가 0)이다 — 받는 쪽이 자기 영역 좌표로 옮긴다.
struct PaneDragHandlers {
    let changed: (_ translation: CGSize, _ windowLocation: CGPoint) -> Void
    let ended: () -> Void
    var cancelled: () -> Void = {}
}

/// 잡는 자리(카드 윗가장자리, 이름표). 터미널 표면 위에 겹친 SwiftUI 제스처는 끌기를 받지 못해서(11/15 시험)
/// AppKit 뷰가 마우스를 직접 받는다. 비활성 창에서도 첫 클릭부터 잡힌다(Finder처럼).
/// 몇 pt 움직이기 전에는 끌기로 보지 않고, 그냥 놓으면 누른 것으로 친다(그 패널로 포커스).
struct PaneGrab: NSViewRepresentable {
    struct MenuItem {
        let title: String
        let run: () -> Void
        var separatorBefore = false
    }

    let handlers: PaneDragHandlers?
    let onClick: () -> Void
    let menu: [MenuItem]
    var rightClickOnly = false

    func makeNSView(context: Context) -> PaneGrabView {
        let view = PaneGrabView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: PaneGrabView, context: Context) {
        if handlers == nil { view.cancelDrag() }
        view.handlers = handlers
        view.onClick = onClick
        view.items = menu
        view.rightClickOnly = rightClickOnly
    }
}

class PaneGrabView: NSView {
    var handlers: PaneDragHandlers? {
        didSet {
            if (handlers == nil) != (oldValue == nil) { window?.invalidateCursorRects(for: self) }
        }
    }
    var onClick: (() -> Void)?
    var items: [PaneGrab.MenuItem] = []
    var rightClickOnly = false

    /// 이만큼 움직여야 끌기다 — 눌러서 포커스만 옮기려던 손이 카드를 흔들지 않게.
    static let threshold: CGFloat = 5
    private var start: CGPoint?
    private var dragging = false
    private let cancellation = PaneDragCancellation()

    // With a transparent, full-size title bar AppKit treats a nonopaque NSView
    // as window background. Reserve this hit region before the pane drag threshold.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // In a single-pane tab the hit region overlaps terminal text. Leave left clicks,
        // selection drags and scrolling to the terminal; only claim the context-menu event.
        if rightClickOnly, NSApp.currentEvent?.type != .rightMouseDown { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        if handlers != nil { addCursorRect(bounds, cursor: dragging ? .closedHand : .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        start = event.panePoint
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let handlers, let start, let point = event.panePoint else { return }
        let translation = CGSize(width: point.x - start.x, height: point.y - start.y)
        if !dragging {
            guard hypot(translation.width, translation.height) >= Self.threshold else { return }
            dragging = true
            NSCursor.closedHand.push()
            cancellation.begin(in: window) { [weak self] in self?.cancelDrag() }
        }
        handlers.changed(translation, point)
    }

    fileprivate func cancelDrag() {
        start = nil
        guard dragging else { return }
        dragging = false
        NSCursor.pop()
        cancellation.stop()
        handlers?.cancelled()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelDrag() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        if dragging {
            guard let point = event.panePoint else { cancelDrag(); return }
            handlers?.changed(CGSize(width: point.x - start.x, height: point.y - start.y), point)
            dragging = false
            NSCursor.pop()
            cancellation.stop()
            handlers?.ended()
        } else {
            onClick?()
        }
        self.start = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        for item in items {
            if item.separatorBefore { menu.addItem(.separator()) }
            let entry = NSMenuItem(title: item.title, action: #selector(runItem(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.run
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func runItem(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }
}

/// 이름표: 상태 표시, 이름, 막힌 이유, 경과 시간.
/// 포커스된 패널만 이름이 진하다 — 강조색은 상태 표시와 포커스 테두리에만 쓴다.
struct LegendAction {
    let title: String
    let isEnabled: Bool
    var help: String?
    let run: () -> Void
}

private struct PaneLegend: View {
    let badge: PaneBadge
    let isFocused: Bool
    let isZoomed: Bool
    var action: LegendAction?
    /// 이름 쪽을 잡아 끄는 손잡이. 단추(알림 지우기, 옮기기)는 손잡이 밖에 둔다.
    var grab: PaneGrab?

    static let height: CGFloat = 14
    static let capsuleHeight: CGFloat = 22

    var body: some View {
        HStack(spacing: 4) {
            info
                .overlay { if let grab { grab.padding(-4) } }
            buttons
        }
        .lineLimit(1)
        .fixedSize()
        .frame(height: Self.height)
    }

    private var info: some View {
        HStack(spacing: 4) {
            // 표시가 없으면 자리도 두지 않는다 — 떠 있는 캡슐은 짧을수록 아래 글자를 덜 가린다.
            if let attention = badge.attention, attention >= .working {
                AgentStateMark(attention: attention)
            }
            Text(badge.title)
                .font(.system(size: 11.5, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(Color(isFocused ? Chrome.textPrimary : Chrome.textSecondary))
            if let detail = badge.detail {
                Text(detail)
                    .font(.system(size: 11, weight: badge.attention == .blocked ? .semibold : .regular))
                    .foregroundStyle(badge.attention == .blocked ? Color(Chrome.accent) : Color(Chrome.textTertiary))
            }
            if badge.showsAge, let since = badge.since {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(PaneBadge.age(since: since, now: context.date))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color(Chrome.textTertiary))
                }
            }
            if isZoomed {
                Text("확대")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(Chrome.textTertiary))
            }
        }
        .help(badge.help + "\n끌어서 가운데는 교환, 가장자리는 분할, 탭은 이동 · ⌥⌘ 드래그")
    }

    @ViewBuilder
    private var buttons: some View {
            if let notice = badge.notice {
                // 노치의 ×와 같다: 노치에서 지우면 sm에서도, 여기서 지우면 노치에서도 사라진다.
                Button { MainActor.assumeIsolated { NotchOwner.shared.dismiss(notice.id) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Color(Chrome.textTertiary))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("알림 지우기 (노치에서도 지워짐)")
            }
            if let action {
                Button(action: action.run) {
                    Text(action.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(action.isEnabled ? Chrome.textSecondary : Chrome.textTertiary))
                        .underline(action.isEnabled)
                }
                .buttonStyle(.plain)
                .disabled(!action.isEnabled)
                .help(action.help ?? action.title)
                .padding(.leading, 4)
            }
    }
}

/// 탭에 하나만 둔다. 일반 클릭은 그대로 터미널로 보내고 ⌥⌘ 드래그만 직접 받는다.
struct PaneFocusMonitor: NSViewRepresentable {
    let frames: [String: CGRect]
    let notch: BottomNotch
    let onPress: (String) -> Void
    let drag: (String) -> PaneDragHandlers

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.input = self
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.input = nil
        view.cancelDrag()
    }

    final class MonitorView: PaneGrabView {
        var input: PaneFocusMonitor? {
            didSet { if oldValue?.frames.count != input?.frames.count { updateMonitor() } }
        }
        private var monitor: Any?
        override var isFlipped: Bool { true }
        override func resetCursorRects() {}

        private func pane(at event: NSEvent) -> String? {
            guard let input, let window, event.window === window else { return nil }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), !input.notch.contains(point, in: bounds) else { return nil }
            return input.frames.first { $0.value.contains(point) }?.key
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == [.command, .option],
                  pane(at: event) != nil else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let id = pane(at: event) else { return }
            handlers = input?.drag(id)
            super.mouseDown(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            handlers = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        private func updateMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil, let input, input.frames.count > 1 else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, let id = self.pane(at: event) { self.input?.onPress(id) }
                return event
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

// MARK: - 배치 데이터로 그리는 탭

/// 세션 층의 배치(`WorkspaceLayout`) 탭 하나. 모양은 위의 카드 그대로이고, 다른 점은 원본이 파일이라는 것뿐이다.
/// 끌기는 화면에서만 미리 보이고 놓을 때 한 번 명령을 보낸다. 고르는 상자 자리는 데이터에 쓰기 전의 미리보기다.
struct LayoutTabView: View {
    @EnvironmentObject private var appState: AppState
    let layout: WorkspaceLayout
    let tab: WorkspaceLayout.Tab
    let workspace: Workspace
    @ObservedObject var interaction: LayoutInteraction
    let directory: PeerDirectory
    /// 겹쳐 둔 탭 가운데 지금 보이는 탭인가. 숨은 탭은 포커스 테두리·호버·클릭·키 입력을 받지 않는다.
    var isShown = true
    @State private var drag: (path: [Int], sizes: [Double])?
    @State private var movingPane: String?
    @State private var resizeTransition: Int?
    @State private var mounted: Set<String> = []
    @Environment(\.bottomNotch) private var notch
    @EnvironmentObject private var terminalLayout: TerminalLayoutTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 배치가 바뀌면(나누기·닫기·확대·고르는 상자 자리) 카드가 새 자리로 미끄러진다. 튀지 않는 스프링이다 —
    /// 사람이 던진 움직임이 아니라 명령의 결과라서 넘쳤다 돌아올 까닭이 없다(apple-design: damping 1.0).
    static let layoutSpring = Animation.spring(response: 0.32, dampingFraction: 1.0)
    /// 위 스프링이 눈에 띄게 움직이는 시간. 그동안 터미널은 크기를 그대로 두고, 멈춘 뒤 한 번만 새 크기를 받는다 —
    /// 프레임마다 크기를 바꾸면 에이전트가 프레임마다 화면을 다시 그린다.
    static let layoutSettle: TimeInterval = 0.26

    /// 애니메이션을 거는 모양: 끄는 중의 몫은 넣지 않는다(끄는 동안은 손을 1:1로 따라가야 한다).
    struct Shape: Equatable {
        let root: LayoutNode
        let zoom: String?
        let placeholder: String?

        /// 고른 자리 그대로 새 패널이 왔다면 크기를 다시 보류하지 않는다. 새 터미널이 0×0으로 기다리게 된다.
        func replacesPicker(in old: Shape) -> Bool {
            guard let pending = old.placeholder, placeholder == nil, zoom == nil,
                  let index = old.root.paneIDs.firstIndex(of: pending) else { return false }
            let ids = root.paneIDs
            guard ids.indices.contains(index), !old.root.paneIDs.contains(ids[index]) else { return false }
            return old.root.swappingPanes(pending, ids[index]) == root
        }
    }

    private var workspaceKey: String { LayoutDirectory.key(workspace: layout.workspace, host: layout.host) }

    /// 지금 그릴 트리: 파일 → 놓은 직후의 모양 → 끄는 중의 모양 → 상자 자리.
    private var root: LayoutNode {
        var node = settledRoot
        if let drag { node = node.resizing(path: drag.path, sizes: drag.sizes) }
        return pending?.preview(in: node) ?? node
    }

    /// 파일 → 놓은 직후의 모양(끄는 중 제외).
    private var settledRoot: LayoutNode {
        interaction.root(of: tab, in: layout)
    }

    private var shape: Shape {
        let node = pending?.preview(in: settledRoot) ?? settledRoot
        return Shape(root: node, zoom: pending == nil ? tab.zoom : nil, placeholder: pending?.paneID)
    }

    private func holdTerminalsWhileMoving() {
        guard isShown, !reduceMotion else { return }
        let transition = terminalLayout.begin()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.layoutSettle) { terminalLayout.finish(transition) }
    }

    private var pending: LayoutInteraction.Draft? {
        guard let pending = interaction.pending, pending.isIn(workspaceKey, tab) else { return nil }
        return pending
    }

    private var focused: String? {
        if let pending { return pending.paneID }
        if let override = interaction.focusOverrides[workspaceKey], tab.root.paneIDs.contains(override) {
            return override
        }
        return tab.focus
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let tree = root
            let zoomed = pending == nil ? tab.zoom.flatMap { tree.paneIDs.contains($0) ? $0 : nil } : nil
            // 확대 시 본 적 있는 이웃만 뒤에 둔다. 확대된 채로 처음 연 탭의 나머지 셸을 깨우지 않는다.
            let ids = tree.paneIDs.filter { zoomed == nil || zoomed == $0 || mounted.contains($0) }
            let frames = tree.frames(in: bounds, gap: TabPanesView.gap)
            let boundaries = zoomed == nil && pending == nil && isShown ? tree.boundaries(in: bounds, gap: TabPanesView.gap) : []
            let multiple = tree.paneIDs.count > 1
            ZStack(alignment: .topLeading) {
                ForEach(ids, id: \.self) { id in
                    if let normal = frames[id] {
                        let frame = zoomed == id ? bounds : normal
                        let hidden = zoomed != nil && id != zoomed
                        let lifted = movingPane == id
                        paneView(id, multiple: multiple, zoomed: zoomed != nil,
                                 cuts: CardCuts.of(frame: frame, in: bounds.size, notch: notch))
                            .environment(\.paneShown, isShown && !hidden)
                            .opacity(hidden ? 0 : 1)
                            .allowsHitTesting(!hidden && pending == nil)
                            .accessibilityHidden(hidden)
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                            // 새 자리(고르는 상자)는 이웃 아래에 깔려, 이웃이 물러나는 만큼 드러난다. 최종 자리에
                            // 먼저 떠서 아직 줄어드는 이웃 위에 겹쳐 비치지 않게. 확대되는 패널은 맨 위에서 커진다.
                            // 끌리는 카드는 모든 카드 위로 들린다.
                            .zIndex(lifted ? 3 : id == pending?.paneID ? 0 : id == zoomed ? 2 : 1)
                    }
                }
                ForEach(Array(boundaries.enumerated()), id: \.offset) { _, boundary in
                    LayoutGapHandle(boundary: boundary) { point in
                        if resizeTransition == nil { resizeTransition = terminalLayout.begin() }
                        drag = (boundary.path, boundary.sizes(at: point, gap: TabPanesView.gap))
                    } onEnd: {
                        if let drag { appState.commitResize(boundary, sizes: drag.sizes, tab: tab, in: layout) }
                        drag = nil
                        finishResize()
                    }
                }
            }
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            .overlay {
                if isShown && pending == nil && zoomed == nil && (multiple || layout.tabs.count > 1) {
                    PaneFocusMonitor(frames: frames, notch: notch, onPress: { id in
                        if focused != id && mayFocus() { appState.focusLayoutPane(id, in: layout) }
                    }, drag: moveHandlers)
                    .transition(.identity)
                }
            }
            .onChange(of: ids, initial: true) { _, live in
                if mounted != Set(live) { mounted = Set(live) }
            }
            .coordinateSpace(name: TabPanesView.space)
            .animation(isShown && !reduceMotion ? Self.layoutSpring : nil, value: shape)
        }
        .onChange(of: shape) { old, new in
            if drag == nil && !new.replacesPicker(in: old) { holdTerminalsWhileMoving() }
        }
        .onDisappear { cancelGestures() }
        // 탭이 앞에 나오면 그 탭의 포커스된 패널이 바로 키를 받는다 — 전에는 떼어 낸 터미널과 함께 키 받을
        // 곳이 사라져, 탭을 바꾼 뒤 한 번 눌러야 글자가 들어갔다.
        .onAppear { if isShown { focusKeyboard() } }
        .onChange(of: isShown) { _, shown in
            if shown { focusKeyboard() } else { cancelGestures() }
        }
        // 테두리와 키가 같은 패널을 가리키게. 세션 층은 누가 그렇게 하라고 할 때만 포커스를 옮긴다 — `sm focus`,
        // 포커스된 패널 닫기, SEOL의 클릭·호버. 배치만 바꾸는 명령(split·move·arrange)은 옮기지 않으니(11/01),
        // 에이전트가 패널을 붙여도 SEOL이 치던 패널의 키는 그대로다.
        .onChange(of: focused) { _, _ in if isShown { focusKeyboard() } }
    }

    private func finishResize() {
        if let token = resizeTransition { terminalLayout.finish(token); resizeTransition = nil }
    }

    private func cancelGestures() {
        finishResize()
        drag = nil
        if movingPane != nil { interaction.paneDrag.clear(); movingPane = nil }
    }

    private func focusKeyboard() {
        guard let focused, pending == nil, layout.panes[focused] != nil || tab.root.paneIDs.contains(focused) else { return }
        appState.layoutTerminals.session(for: focused, in: layout, workspace: workspace)
            .focusTerminal { mayFocus(focused) }
    }

    private func mayFocus(_ pane: String? = nil) -> Bool {
        isShown && pending == nil && appState.mayFocusLayoutTab(tab.id, workspaceID: workspace.id, layoutKey: workspaceKey, pane: pane)
    }

    @ViewBuilder
    private func paneView(_ id: String, multiple: Bool, zoomed: Bool, cuts: CardCuts) -> some View {
        if let pending, pending.paneID == id {
            NotchedCardShape(cuts: cuts, radius: TabPanesView.radius)
                .fill(Color(Chrome.pane))
                .overlay { if isShown { PaneRim(isFocused: true) } }
        } else {
            let visible = isShown && (!zoomed || tab.zoom == id)
            let interactive = visible && pending == nil
            let session = appState.layoutTerminals.session(for: id, in: layout, workspace: workspace)
            PaneCard(session: session,
                     badge: visible && multiple ? badge(for: id, session: session) : PaneBadge(title: session.name),
                     isFocused: interactive && multiple && focused == id,
                     isZoomed: zoomed,
                     onFocus: { if interactive && mayFocus() && focused != id { appState.focusLayoutPane(id, in: layout) } },
                     onClose: multiple && interactive ? { appState.requestLayoutClose(.pane(id), in: layout) } : nil,
                     onZoom: { appState.zoomLayoutPane(id, in: layout) },
                     onSplit: interactive ? { axis in appState.beginLayoutSplit(axis, in: layout, beside: id) } : nil,
                     showsLegend: multiple,
                     legendAction: visible && multiple ? migrateAction(for: id, session: session) : nil,
                     // Fine 탭은 Claude·Codex만 보인다 — 에이전트(peer 행)가 있는 패널에만.
                     onMoveToFine: interactive && agent(for: id) != nil && !isInTmux(id)
                        ? { appState.moveLayoutPaneToFine(id, in: layout) } : nil,
                     onHoverFocus: interactive && multiple && drag == nil && movingPane == nil ? {
                         // 설정 창 뒤에서 재배치되는 작업 창은 마우스가 지나가도 입력 대상을 바꾸지 않는다.
                         guard mayFocus(), focused != id, !interaction.paneDrag.isDragging,
                               let window = session.terminalView?.window, NSApp.isActive, NSApp.keyWindow === window,
                               NSEvent.pressedMouseButtons == 0, interaction.acceptsHover(at: NSEvent.mouseLocation) else { return }
                         appState.focusLayoutPane(id, in: layout, hover: true)
                         session.focusTerminal { mayFocus(id) }
                     } : nil,
                     cuts: cuts,
                     drag: interactive && !zoomed && (multiple || layout.tabs.count > 1) ? moveHandlers(for: id) : nil,
                     isLifted: movingPane == id)
                .environment(\.paneFocused, interactive && (!multiple || focused == id))
                .environment(\.paneFocusIsCurrent, { mayFocus(id) })
        }
    }

    private func moveHandlers(for id: String) -> PaneDragHandlers {
        let session = interaction.paneDrag
        return PaneDragHandlers(changed: { _, point in
            if movingPane == nil { movingPane = id }
            session.update(at: point, moving: id, in: layout, tab: tab, root: settledRoot)
        }, ended: {
            movingPane = nil
            guard let target = session.finish(in: layout, tab: tab), isShown else { return }
            switch target {
            case .split(let other, let side):
                appState.dockLayoutPane(id, beside: other, side: side, tab: tab, in: layout)
            case .swap(let other):
                appState.swapLayoutPanes(id, other, tab: tab, in: layout)
            case .tab(let dest):
                appState.movePane(id, toTab: dest, in: layout)
            case .newTab:
                appState.movePane(id, toTab: nil, in: layout)
            }
        }, cancelled: {
            movingPane = nil
            session.clear()
        })
    }

    /// 아직 tmux에 남은 에이전트를 sm 세션으로 옮기는 버튼. 쉬는 중일 때만 켠다 — 일하는 중에 옮기면
    /// 그 턴이 끊긴다. 하네스 lane(dori-*)은 등록부 주소를 하네스가 먼저 바꿔야 해서 하네스가 옮긴다.
    private func migrateAction(for id: String, session: TerminalSession) -> LegendAction? {
        guard isInTmux(id), let (name, host) = layout.agent(inPane: id) else { return nil }
        if name.hasPrefix("dori-") {
            return LegendAction(title: "하네스가 옮김", isEnabled: false,
                                help: "하네스가 등록부 주소를 바꾼 뒤 옮긴다", run: {})
        }
        let idle = agent(for: id).map { $0.state == .idle } ?? false
        return LegendAction(title: "sm으로 옮기기", isEnabled: idle,
                            help: idle ? "같은 대화를 sm 세션으로 옮긴다" : "쉬는 상태가 되면 옮길 수 있다",
                            run: { appState.migrateToSessionLayer(name, host: host) })
    }

    /// 이 패널의 에이전트 — 배치가 말하는 세션 이름(이름이 곧 세션이자 peer 이름)으로 찾는다.
    private func agent(for id: String) -> PeerAgent? {
        guard let (name, host) = layout.agent(inPane: id) else { return nil }
        return directory.paneAgent(name: name, host: host)
    }

    private func badge(for id: String, session: TerminalSession) -> PaneBadge {
        let title = layout.panes[id]?.session ?? session.name
        var badge = agent(for: id)
            .map { PaneBadge(agent: $0, attention: directory.attention(of: $0), notice: directory.notice(for: $0), title: title) }
            ?? directory.terminalNotice(for: session).map { PaneBadge(title: title, notice: $0) }
            ?? PaneBadge(title: title)
        // 아직 tmux에 남은 에이전트. 쉬는 상태가 되면 sm으로 옮길 수 있다.
        if isInTmux(id), badge.detail == nil { badge.detail = "tmux" }
        return badge
    }

    /// 에이전트가 아직 tmux 칸에서 도는가. 배치의 tmux_pane은 옮긴 뒤에도 보기 창으로 남으므로
    /// 그것만으로는 모른다 — peer가 보고하는 위치(target)가 tmux 칸(`%NN`)이면 아직 tmux다.
    private func isInTmux(_ id: String) -> Bool {
        guard layout.panes[id]?.tmuxPane != nil, let agent = agent(for: id) else { return false }
        return agent.target.hasPrefix("%")
    }
}

/// 배치 경계선의 손잡이(카드 사이 틈 전체). 끄는 동안은 화면만, 놓을 때 한 번.
private struct LayoutGapHandle: View {
    let boundary: LayoutBoundary
    let onChange: (CGPoint) -> Void
    let onEnd: () -> Void
    @State private var isHovering = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: boundary.line.width, height: boundary.line.height)
            .offset(x: boundary.line.minX, y: boundary.line.minY)
            .onHover { hovering in
                guard hovering != isHovering else { return }
                isHovering = hovering
                if hovering {
                    (boundary.dir == .row ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named(TabPanesView.space))
                    .onChanged { onChange($0.location) }
                    .onEnded { _ in onEnd() }
            )
    }
}
