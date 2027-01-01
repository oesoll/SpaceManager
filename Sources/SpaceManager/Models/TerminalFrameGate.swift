import AppKit
import GhosttyTerminal

/// Only the active grid is useful when choosing a handoff. Reading beyond its
/// row count causes libghostty to copy and split the entire scrollback.
struct TerminalFrameGate {
    struct Frame: Equatable {
        let columns: UInt16
        let rows: UInt16
        let text: String

        @MainActor static func read(_ view: GhosttyTerminalView) -> Frame? {
            guard let grid = view.gridSize, grid.rows > 0, grid.columns > 0,
                  let text = view.readText(lastLines: Int(grid.rows)) else { return nil }
            return Frame(columns: grid.columns, rows: grid.rows, text: text)
        }
    }

    enum Decision: Equatable { case wait, identical, changed, blank, exited }

    let previous: Frame?
    let blankTimeout: TimeInterval
    private var blankSince: TimeInterval?
    private var firstInk: TimeInterval?
    private var changedAt: TimeInterval = 0
    private var last: Frame?

    init(previous: Frame?, blankTimeout: TimeInterval) {
        self.previous = previous
        self.blankTimeout = blankTimeout
    }

    mutating func inspect(_ frame: Frame?, elapsed: TimeInterval) -> Decision {
        guard let frame else { blankSince = nil; return .wait }
        if frame != last { last = frame; changedAt = elapsed }
        guard !frame.text.isEmpty else {
            firstInk = nil
            if blankSince == nil { blankSince = elapsed }
            return elapsed - (blankSince ?? elapsed) >= blankTimeout ? .blank : .wait
        }
        blankSince = nil
        if frame == previous { return .identical }
        if firstInk == nil { firstInk = elapsed }
        // One more display interval for a fresh screen. Give a repaint over an
        // existing scene a little longer, but don't wait on animated status lines.
        let quiet: TimeInterval = previous == nil ? 0.025 : 0.09
        if elapsed - changedAt >= quiet || elapsed - (firstInk ?? elapsed) >= 0.45 { return .changed }
        return .wait
    }

    /// Sleeps between samples and goes quiet on a slow, still blank SSH connection.
    @MainActor static func observe(_ view: GhosttyTerminalView, previous: Frame?, timeout: TimeInterval,
                                  completion: @escaping @MainActor (Decision) -> Void) -> Task<Void, Never> {
        Task { @MainActor [weak view] in
            let start = ProcessInfo.processInfo.systemUptime
            var gate = TerminalFrameGate(previous: previous, blankTimeout: timeout)
            var interval = 0.024
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) }
                catch { return }
                guard !Task.isCancelled, let view else { return }
                if view.processHasExited || view.failedToStart { completion(.exited); return }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let decision = gate.inspect(Frame.read(view), elapsed: elapsed)
                if decision != .wait, view.isProcessRunning { completion(decision); return }
                interval = gate.firstInk != nil ? 0.032 : min(0.18, interval * 1.45)
                if let blankSince = gate.blankSince {
                    interval = min(interval, max(0.01, blankSince + timeout - elapsed))
                }
            }
        }
    }
}
