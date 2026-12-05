import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import SpaceManager

@MainActor
struct PaneRimTests {
    @Test func hostedRimsSnapOnMountAndFadeOnFocusSwitch() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: rims(focusLeft: true))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        let views = rimViews(in: host)
        let focused = views.first { $0.isFocused }
        let unfocused = views.first { !$0.isFocused }
        let left = try #require(focused)
        let right = try #require(unfocused)
        let outgoing = try accentLayer(in: left)
        let incoming = try accentLayer(in: right)
        #expect(outgoing.opacity == 1 && incoming.opacity == 0)
        #expect(opacityAnimations(on: outgoing).isEmpty)
        #expect(opacityAnimations(on: incoming).isEmpty)

        let captureDirectory = ProcessInfo.processInfo.environment["SM_RIM_CAPTURE_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let captureDirectory { try capture(host, named: "before", in: captureDirectory) }

        host.rootView = rims(focusLeft: false)
        host.layoutSubtreeIfNeeded()

        #expect(!left.isFocused && right.isFocused)
        #expect(outgoing.opacity == 0 && incoming.opacity == 1)
        let fadeOut = opacityAnimations(on: outgoing).map(\.duration)
        let fadeIn = opacityAnimations(on: incoming).map(\.duration)
        print("hosted rim fade in: \(fadeIn) s; fade out: \(fadeOut) s")
        #expect(fadeIn == [0.12])
        #expect(fadeOut == [0.15])

        host.displayIfNeeded()
        CATransaction.flush()
        let deadline = ContinuousClock.now + .milliseconds(500)
        var midFade: (Float, Float)?
        while ContinuousClock.now < deadline {
            if let old = outgoing.presentation()?.opacity, let new = incoming.presentation()?.opacity,
               (0.05..<0.95).contains(old), (0.05..<0.95).contains(new) {
                midFade = (old, new)
                break
            }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        let (old, new) = try #require(midFade, "Expected both native rims in flight before reversing")
        host.rootView = rims(focusLeft: true)
        host.layoutSubtreeIfNeeded()
        let leftReversal = opacityAnimations(on: outgoing).first
        let rightReversal = opacityAnimations(on: incoming).first
        let leftStart = try #require(leftReversal?.fromValue as? Float)
        let rightStart = try #require(rightReversal?.fromValue as? Float)
        print("rim reversal: sampled \(old), \(new); restarted from \(leftStart), \(rightStart)")
        #expect((0..<1).contains(leftStart) && (0..<1).contains(rightStart))
        #expect(abs(leftStart - old) < 0.15 && abs(rightStart - new) < 0.15)
        #expect(outgoing.opacity == 1 && incoming.opacity == 0)

        if let captureDirectory {
            host.rootView = rims(focusLeft: false)
            host.layoutSubtreeIfNeeded()
            try capture(host, named: "after", in: captureDirectory)
        }
    }

    private func rims(focusLeft: Bool) -> some View {
        HStack {
            PaneRim(isFocused: focusLeft)
            PaneRim(isFocused: !focusLeft)
        }
        .frame(width: 240, height: 100)
    }

    private func rimViews(in view: NSView) -> [PaneRimView] {
        if let rim = view as? PaneRimView { return [rim] }
        return view.subviews.flatMap { rimViews(in: $0) }
    }

    private func accentLayer(in rim: PaneRimView) throws -> CALayer {
        let accent = rim.layer?.sublayers?.first { layer in
            layer.sublayers?.contains { $0 is CAGradientLayer } == true
        }
        return try #require(accent)
    }

    private func opacityAnimations(on layer: CALayer) -> [CABasicAnimation] {
        (layer.animationKeys() ?? []).compactMap { layer.animation(forKey: $0) as? CABasicAnimation }
            .filter { $0.keyPath == "opacity" }
    }

    private func capture(_ host: NSView, named name: String, in directory: URL) throws {
        let bounds = host.bounds
        let capture = host.bitmapImageRepForCachingDisplay(in: bounds)
        let bitmap = try #require(capture)
        host.cacheDisplay(in: bounds, to: bitmap)
        let data = bitmap.representation(using: .png, properties: [:])
        try #require(data).write(to: directory.appendingPathComponent(name + ".png"))
    }
}
