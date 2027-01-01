import SwiftUI

/// Keeps the reading position when older lines arrive or the live tail advances.
struct Terminal: UIViewRepresentable {
    let frame: Frame
    let size: CGFloat
    let focused: Bool
    let canLoad: Bool
    let older: () -> Void
    let select: () -> Void
    @Binding var away: Bool
    let jump: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.contentInsetAdjustmentBehavior = .never
        view.textContainerInset = UIEdgeInsets(top: 8, left: 13, bottom: 14, right: 13)
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byWordWrapping
        view.tintColor = UIColor(Chrome.accent)
        view.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.touch))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        let pull = UIRefreshControl()
        pull.addTarget(context.coordinator, action: #selector(Coordinator.more), for: .valueChanged)
        view.refreshControl = pull
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.parent
        coordinator.parent = self
        let refresh = view.refreshControl
        refresh?.isEnabled = canLoad
        refresh?.isHidden = !canLoad
        let force = old.jump != jump
        let changed = coordinator.initial || old.frame.text != frame.text || old.size != size
        guard changed || force else { return }

        let previous = view.contentOffset.y
        let following = coordinator.initial || force || (!away && !view.isDragging && !view.isDecelerating)
        let preceding = !coordinator.initial && frame.text.hasSuffix(old.frame.text)
        let height = view.contentSize.height
        let range = view.selectedRange
        coordinator.initial = false
        coordinator.updating = true
        if changed {
            view.attributedText = Self.render(frame.text, size: size)
            if range.length > 0 && NSMaxRange(range) <= view.textStorage.length {
                view.selectedRange = range
            }
        }
        view.layoutIfNeeded()
        coordinator.updating = false
        // Wait for the SwiftUI parent to give the text container its final width.
        coordinator.version += 1
        let version = coordinator.version
        DispatchQueue.main.async { [weak view, weak coordinator] in
            guard let view, let coordinator, coordinator.version == version, !view.isDragging else { return }
            view.layoutIfNeeded()
            let y = following ? view.contentSize.height - view.bounds.height :
                previous + (preceding ? view.contentSize.height - height : 0)
            view.setContentOffset(CGPoint(x: 0, y: max(0, y)), animated: false)
            coordinator.scrollViewDidScroll(view)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: Terminal
        var version = 0
        var initial = true
        var updating = false
        init(_ view: Terminal) { parent = view }

        @objc func more(_ sender: UIRefreshControl) {
            sender.endRefreshing()
            if parent.canLoad { parent.older() }
        }
        @objc func touch() { if !parent.focused { parent.select() } }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !updating else { return }
            let away = scrollView.contentSize.height - scrollView.bounds.height - scrollView.contentOffset.y > 42
            if parent.away != away { parent.away = away }
        }
    }

    private static func render(_ text: String, size: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let normal = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bold = UIFont.monospacedSystemFont(ofSize: size, weight: .semibold)
        let small = UIFont.monospacedSystemFont(ofSize: max(11, size - 1), weight: .regular)
        let body = UIColor.pair(0xd0d0d2, 0x2a2a2e)
        let quiet = UIColor.pair(0x9d9da3, 0x6e6e73)
        let blue = UIColor.pair(0x9cbcef, 0x2f6bd6)
        let green = UIColor.pair(0x97c99b, 0x2f7d3b)
        let pink = UIColor(Chrome.accent)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let prompt = line.hasPrefix("› ") || line.hasPrefix("❯ ")
            let peer = line.hasPrefix("◆ ")
            let tool = line.hasPrefix("⏺ ") || line.hasPrefix("  ⎿") ||
                (line.hasPrefix("● ") && (line.contains(" | ") || line.contains(" : ")))
            let status = line.hasPrefix("[working") || line.hasPrefix("[blocked") || line.hasPrefix("⚠")
            let start = result.length
            let font = prompt || peer ? bold : (tool ? small : normal)
            let fg = peer ? blue : status ? pink : tool ? quiet : body
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg, .paragraphStyle: paragraph]
            if prompt { attrs[.backgroundColor] = UIColor.pair(0x303136, 0xeeeeec) }
            result.append(NSAttributedString(string: line + (index + 1 < lines.count ? "\n" : ""), attributes: attrs))
            if prompt || line.hasPrefix("● ") || line.hasPrefix("⏺ ") {
                result.addAttribute(.foregroundColor, value: prompt ? pink : green, range: NSRange(location: start, length: 1))
            }
        }
        return result
    }
}
