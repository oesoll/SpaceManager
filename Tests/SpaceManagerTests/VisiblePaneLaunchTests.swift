import AppKit
import XCTest
@testable import SpaceManager

/// Exercise the actual state stream → director → sized Ghostty PTY → sm-session
/// command. The backend sleeps before its first frame so overlap is observable.
@MainActor
final class VisiblePaneLaunchTests: XCTestCase {
    private func withBackend(_ run: (URL) throws -> Void) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = String(cString: getpwuid(getuid())!.pointee.pw_dir)
        try XCTSkipIf(NSHomeDirectory() == realHome, "use scripts/test-isolated.sh")
        let file = URL(fileURLWithPath: SessionLayer.executable)
        let bin = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let events = bin.appendingPathComponent("launch-events")
        try """
        #!/bin/sh
        events="${0%/*}/launch-events"
        case "$1" in
        state) while read -r line; do case "$line" in
          +sleepy) printf '{"name":"sleepy","state":"asleep"}\\n'
            while [ ! -s "$events" ]; do sleep .02; done
            printf '{"name":"sleepy","state":"ready"}\\n';;
          +*) printf '{"name":"%s","state":"ready"}\\n' "${line#+}";;
          esac; done ;;
        screen) exec sleep 15 ;;
        attach) echo "+$2" >> "$events"
          case "$2" in held*) exec cat ;; esac
          sleep .35; echo "-$2" >> "$events"
          printf 'ready: %s\\r\\n' "$2"; exec cat ;;
        esac
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        defer {
            SessionStateHub.stopAll()
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: events)
        }
        _ = NSApplication.shared
        try run(events)
    }

    func testSilentViewersReleaseCapacityForOtherPanesWithoutBeingRestarted() {
        let starts = VisiblePaneStarts(setupTimeout: 0.3)
        var opened: [Int] = []
        let ids = (0..<7).map { _ in UUID() }
        defer { ids.forEach { starts.finish($0) } }
        for (i, id) in ids.enumerated() {
            starts.enqueue(id, host: i == 6 ? "other" : "slow") { opened.append(i) }
        }
        starts.finish(ids[5])
        let deadline = Date().addingTimeInterval(3)
        while opened.count < 6, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(opened, [0, 1, 2, 3, 6, 4])
    }

    func testColdPaneAttachmentsOverlapWithoutLaunchingAnUnboundedBurst() throws {
        try withBackend(measureLaunches)
    }

    private func measureLaunches(_ events: URL) throws {
        for n in [4, 8] {
            try Data().write(to: events)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let sessions = (0..<n).map { i in
                TerminalSession(name: "pane\(i)", workingDirectory: NSHomeDirectory(),
                                attachment: .agent(name: "pane\(i)", host: "mock", agent: nil))
            }
            defer { sessions.forEach { $0.cleanup(force: true) } }
            let directors = try sessions.map { try XCTUnwrap($0.stageDirector) }
            for (i, director) in directors.enumerated() {
                director.stage.frame = NSRect(x: i % 4 * 160, y: i / 4 * 160, width: 160, height: 160)
                window.contentView!.addSubview(director.stage)
            }
            let started = ProcessInfo.processInfo.systemUptime
            for director in directors { director.begin(); director.begin() }
            func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - started }
            let submit = elapsed()
            var first: Double?, all = false
            while elapsed() < 10 {
                let ready = directors.filter { $0.stage.live != nil && !$0.stage.isCovered }.count
                if first == nil && ready > 0 { first = elapsed() }
                if ready == n { all = true; break }
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            let lines = try String(contentsOf: events, encoding: .utf8).split(separator: "\n")
            var active = 0, peak = 0
            for line in lines {
                active += line.first == "+" ? 1 : -1
                peak = max(peak, active)
            }
            print(String(format: "COLD-ATTACH panes=%d submit=%.3fs first=%.3fs all=%.3fs peak=%d",
                         n, submit, first ?? -1, elapsed(), peak))
            XCTAssertTrue(all, "some panes never revealed")
            XCTAssertTrue(directors.allSatisfy {
                $0.stage.live?.readText(lastLines: 8)?.contains("ready:") == true
            }, "a reveal without a backend frame must not count")
            XCTAssertEqual(lines.filter { $0.first == "+" }.count, n)
            XCTAssertEqual(Set(lines.filter { $0.first == "+" }.map(String.init)),
                           Set((0..<n).map { "+pane\($0)@mock" }))
            XCTAssertGreaterThan(peak, 1, "panes connected one at a time")
            XCTAssertLessThanOrEqual(peak, 4, "too many simultaneous cold processes")
            withExtendedLifetime(window) {}
        }
    }

    /// Exercise the same present(shown:) handoff that the SwiftUI wrapper calls
    /// on tab switches without depending on which desktop is active during CI.
    private final class PresentedWindow: NSWindow {
        override var occlusionState: OcclusionState { [.visible] }
    }

    func testSlowLastScreenDoesNotBlockOpeningAnInteractivePane() throws {
        try withBackend { events in
            let window = PresentedWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 190),
                                         styleMask: [.titled], backing: .buffered, defer: false)
            let session = TerminalSession(name: "sleepy", workingDirectory: NSHomeDirectory(),
                                          attachment: .agent(name: "sleepy", host: "mock", agent: nil))
            defer { session.cleanup() }
            let director = try XCTUnwrap(session.stageDirector)
            let stage = director.stage
            stage.frame = try XCTUnwrap(window.contentView).bounds
            window.contentView?.addSubview(stage)
            director.begin()
            let deadline = Date().addingTimeInterval(6)
            while stage.isCovered, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            XCTAssertFalse(stage.isCovered)
            XCTAssertTrue(stage.live?.readText(lastLines: 5)?.contains("ready: sleepy") == true)
            XCTAssertEqual(try String(contentsOf: events, encoding: .utf8).filter { $0 == "+" }.count, 1)
            withExtendedLifetime(window) {}
        }
    }

    func testHiddenDisconnectWaitsUntilPresentationAndPreservesTheOldFrame() throws {
        try withBackend { events in
            let window = PresentedWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 190),
                                         styleMask: [.titled], backing: .buffered, defer: false)
            let session = TerminalSession(name: "hidden", workingDirectory: NSHomeDirectory(),
                                         attachment: .agent(name: "hidden", host: "mock", agent: nil))
            defer { session.cleanup() }
            let director = try XCTUnwrap(session.stageDirector)
            let host = TerminalHostView(frame: try XCTUnwrap(window.contentView).bounds)
            window.contentView = host
            host.showStage(director.stage)
            func wait(_ condition: () -> Bool) -> Bool {
                let deadline = Date().addingTimeInterval(6)
                while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                return condition()
            }
            host.present(director, shown: true)
            XCTAssertTrue(wait { director.stage.live != nil && !director.stage.isCovered })
            let first = try XCTUnwrap(director.stage.live)
            let pid = try XCTUnwrap(first.foregroundProcessIdentifier)
            host.present(director, shown: false)
            XCTAssertTrue(session.canKeepWarm)
            kill(pid, SIGKILL)
            XCTAssertTrue(wait { first.processHasExited })
            director.apply("ready")
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            XCTAssertFalse(director.isActive)
            XCTAssertFalse(session.isReconnecting)
            XCTAssertTrue(director.stage.scene === first)
            XCTAssertEqual(try String(contentsOf: events, encoding: .utf8).filter { $0 == "+" }.count, 1)
            host.present(director, shown: true)
            XCTAssertTrue(wait { director.stage.live != nil && !director.stage.isCovered })
            XCTAssertFalse(director.stage.live === first)
            XCTAssertEqual(try String(contentsOf: events, encoding: .utf8).filter { $0 == "+" }.count, 2)
            withExtendedLifetime(window) {}
        }
    }

    func testSwitchDropsColdBacklogAndKeepsTheNewTabsFocusAndLiveSurface() throws {
        try withBackend { events in
            let window = PresentedWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 240),
                                         styleMask: [.titled], backing: .buffered, defer: false)
            let names = (0..<8).map { "held\($0)" } + ["selected", "never-shown"]
            let sessions = names.map {
                TerminalSession(name: $0, workingDirectory: NSHomeDirectory(),
                                attachment: .agent(name: $0, host: "mock", agent: nil))
            }
            defer { sessions.forEach { $0.cleanup() } }
            let directors = try sessions.map { try XCTUnwrap($0.stageDirector) }
            let hosts = directors.map { director in
                let host = TerminalHostView(frame: window.contentView!.bounds)
                window.contentView!.addSubview(host)
                host.showStage(director.stage)
                host.present(director, shown: false)
                return host
            }
            func wait(_ condition: () -> Bool) -> Bool {
                let deadline = Date().addingTimeInterval(8)
                while !condition(), Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                return condition()
            }
            func launches() -> [Substring] {
                ((try? String(contentsOf: events, encoding: .utf8)) ?? "")
                    .split(separator: "\n").filter { $0.first == "+" }
            }
            for i in 0..<8 { hosts[i].present(directors[i], shown: true) }
            XCTAssertTrue(wait { launches().count == 4 })
            let selected = directors[8], started = ProcessInfo.processInfo.systemUptime
            // SwiftUI is free to present the new tab before hiding the old.
            hosts[8].present(selected, shown: true)
            for i in 0..<8 { hosts[i].present(directors[i], shown: false) }
            selected.stage.focus()
            XCTAssertTrue(wait { selected.stage.live != nil && !selected.stage.isCovered },
                          "new tab waited for the old tab's deliberately silent backend")
            print(String(format: "TAB-SWITCH first=%.3fs hidden-or-duplicate-launches=%d",
                         ProcessInfo.processInfo.systemUptime - started, launches().count - 5))
            let live = try XCTUnwrap(selected.stage.live)
            XCTAssertTrue(window.firstResponder === live)
            hosts[8].present(selected, shown: false)
            hosts[8].present(selected, shown: true)
            XCTAssertTrue(selected.stage.live === live)
            XCTAssertEqual(launches().count, 5)
            XCTAssertFalse(launches().contains("+never-shown@mock"))
        }
    }
}
