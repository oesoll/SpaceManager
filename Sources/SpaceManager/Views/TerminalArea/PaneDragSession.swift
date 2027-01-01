import SwiftUI
import AppKit

/// Window-local, top-left coordinates for both AppKit grips and SwiftUI frames.
extension NSEvent {
    var panePoint: CGPoint? {
        guard let content = window?.contentView else { return nil }
        let p = content.convert(locationInWindow, from: nil)
        return content.isFlipped ? p : CGPoint(x: p.x, y: content.bounds.height - p.y)
    }
}

enum PaneDrop: Equatable {
    case split(String, PaneSide)
    case swap(String)
    case tab(String)
    case newTab

    static func hit(_ point: CGPoint, frames: [String: CGRect], moving source: String?) -> PaneDrop? {
        guard let (pane, frame) = frames.first(where: { $0.value.contains(point) }), pane != source else { return nil }
        // The middle swaps two existing panes. New terminals can never replace a pane.
        if let side = PaneSide.at(point, in: frame, edge: source == nil ? 0.51 : 0.30) {
            return .split(pane, side)
        }
        return .swap(pane)
    }
}

struct PaneDropGeometry: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }
    static let newTab = "new-tab-button"
    static let strip = "tab-scroll-clip"
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func paneDropFrame(_ key: String) -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: PaneDropGeometry.self, value: [key: proxy.frame(in: .global)])
        })
    }
}

/// Only the overlay observes this object. Dragging never lays out or resizes a terminal.
final class PaneDragSession: ObservableObject {
    struct Preview: Equatable {
        let frame: CGRect
        let label: String
        var isTab = false
    }

    var area = CGRect.zero
    var chips = [String: CGRect]()
    var notch = BottomNotch.none
    @Published private(set) var preview: Preview?
    private(set) var target: PaneDrop?
    private var origin: String?
    var isDragging: Bool { origin != nil }

    // The mouse can deliver many events within one drop zone. Rebuild the hit map only
    // when its geometry changes, then compute the destination once per zone.
    private struct Geometry: Equatable {
        let area: CGRect
        let root: LayoutNode
        let zoom: String?
        let source: String?
        let beside: String?
        let placement: TerminalPlacement?
    }
    private var geometry: Geometry?
    private var frames = [String: CGRect]()

    func clear() {
        origin = nil
        geometry = nil
        frames.removeAll()
        target = nil
        if preview != nil { preview = nil }
    }

    func update(at point: CGPoint, moving pane: String?, in layout: WorkspaceLayout,
                tab: WorkspaceLayout.Tab, root: LayoutNode, draft: LayoutInteraction.Draft? = nil) {
        let key = LayoutInteraction.tabKey(layout, tab.id)
        if origin == nil { origin = key }
        let result = origin == key ? resolve(at: point, moving: pane, in: layout, tab: tab, root: root, draft: draft) : nil
        target = result?.0
        if preview != result?.1 { preview = result?.1 }
    }

    private func resolve(at point: CGPoint, moving pane: String?, in layout: WorkspaceLayout,
                         tab: WorkspaceLayout.Tab, root: LayoutNode, draft: LayoutInteraction.Draft?) -> (PaneDrop, Preview)? {
        guard area.width > 0, area.height > 0 else { return nil }
        if let pane {
            guard root.paneIDs.contains(pane) else { return nil }
            if let frame = chips[PaneDropGeometry.newTab], frame.contains(point), root.paneIDs.count > 1 {
                return (.newTab, Preview(frame: frame, label: "새 탭으로", isTab: true))
            }
            if let clip = chips[PaneDropGeometry.strip], clip.contains(point) {
                guard let other = layout.tabs.first(where: { chips[$0.id]?.contains(point) == true }),
                      other.id != tab.id, let frame = chips[other.id] else { return nil }
                return (.tab(other.id), Preview(frame: frame.intersection(clip),
                                                label: "\(other.name) 탭으로", isTab: true))
            }
        }

        guard area.contains(point), !notch.contains(point, in: area) else { return nil }
        let key = Geometry(area: area, root: root, zoom: tab.zoom, source: pane,
                           beside: draft?.beside, placement: draft?.placement)
        let unchanged = geometry == key
        if !unchanged {
            geometry = key
            if let draft {
                frames = draft.preview(in: root).frames(in: area, gap: TabPanesView.gap)
                frames[draft.paneID] = nil
            } else {
                frames = tab.zoom.map { [$0: area] } ?? root.frames(in: area, gap: TabPanesView.gap)
            }
        }
        guard let hit = PaneDrop.hit(point, frames: frames, moving: pane) else { return nil }
        if unchanged, hit == target, let preview { return (hit, preview) }
        switch hit {
        case .swap(let id):
            guard let frame = frames[id] else { return nil }
            return (hit, Preview(frame: frame, label: "자리 바꾸기"))
        case .split(let anchor, let side):
            let id = pane ?? "new-pane-preview"
            let next = pane == nil
                ? root.inserting(id, beside: anchor, dir: side.dir, after: side.after)
                : root.docking(id, beside: anchor, side: side)
            if pane != nil && next.sameArrangement(as: root) { return nil }
            guard let slot = next.frames(in: area, gap: TabPanesView.gap)[id] else { return nil }
            let label = TerminalPlacement(side).title + (pane == nil ? "에 추가" : "으로 이동")
            return (hit, Preview(frame: slot, label: label))
        case .newTab, .tab: return nil
        }
    }

    func finish(in layout: WorkspaceLayout, tab: WorkspaceLayout.Tab) -> PaneDrop? {
        defer { clear() }
        return origin == LayoutInteraction.tabKey(layout, tab.id) ? target : nil
    }
}

struct PaneDropOverlay: View {
    @ObservedObject var session: PaneDragSession
    var body: some View {
        if let preview = session.preview {
            let rect = preview.frame.offsetBy(dx: -session.area.minX, dy: -session.area.minY)
            // 탭으로 끌면 안내를 창 안쪽에 붙인다. 상단 탭은 터미널 영역의 위에 있다.
            let tabLabelY = rect.minY < 0 ? rect.maxY + 23 : rect.minY - 23
            let cuts = preview.isTab ? CardCuts.none :
                CardCuts.of(frame: rect, in: session.area.size, notch: session.notch)
            let shape = NotchedCardShape(cuts: cuts, radius: preview.isTab ? 6 : TabPanesView.radius)
            ZStack(alignment: .topLeading) {
                shape.fill(Color(Chrome.accent).opacity(0.13))
                    .overlay(shape.strokeBorder(Color(Chrome.accent), lineWidth: 2))
                    .frame(width: max(0, rect.width), height: max(0, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
                Text(preview.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(Chrome.textPrimary))
                    .lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color(Chrome.raised), in: Capsule())
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                    .position(x: min(max(86, rect.midX), session.area.width - 86),
                              y: preview.isTab ? tabLabelY : rect.midY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Escape and loss of the original window cancel a drag without passing Escape to the PTY.
final class PaneDragCancellation {
    private var monitor: Any?
    private var resignation: NSObjectProtocol?

    func begin(in window: NSWindow?, cancel: @escaping () -> Void) {
        stop()
        guard let window else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard event.window === window, event.keyCode == 53 else { return event }
            cancel()
            return nil
        }
        resignation = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                              object: window, queue: .main) { _ in cancel() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignation { NotificationCenter.default.removeObserver(resignation) }
        monitor = nil
        resignation = nil
    }

    deinit { stop() }
}
