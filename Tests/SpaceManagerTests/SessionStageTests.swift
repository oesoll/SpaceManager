import AppKit
import SwiftUI
import XCTest
@testable import GhosttyTerminal
@testable import SpaceManager

/// 잠든 세션 화면(SEOL 11/01, briefs/sleep-wake-ux.md)을 가짜 세션 층으로 끝까지 돌린다:
/// 잠든 패널은 마지막 화면 + 어두운 막 → 보면 깨우며(막이 숨쉼) 새 attach는 장면 아래에서 그리고 → 준비되고
/// 조용해지면 걷혀 그 자리에서 입력을 받는다(깨는 동안 친 키도 그때 넘어간다). 보는 중에 멈추면 얼리고 키를
/// 기다리며, attach가 밖에서 끊기면 마지막 화면을 둔 채 다시 붙는다.
@MainActor
final class SessionStageTests: XCTestCase {
    // XCTest hosts can be on a different Space from the desktop. Exercise the
    // presented pane independently of WindowServer's global occlusion decision.
    private final class PresentedWindow: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { [.visible] }
    }

    func testSleepingPaneWakesUnderItsLastScreenAndRevealsWhenReady() throws {
        try exerciseWakeAndReconnect(blankReplacement: false)
    }

    func testBlankReplacementReceivesItsFirstKeyWithoutRenderingText() throws {
        try exerciseWakeAndReconnect(blankReplacement: true)
    }

    private func exerciseWakeAndReconnect(blankReplacement: Bool) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        try XCTSkipIf(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL == realHome.standardizedFileURL,
                      "run through scripts/test-isolated.sh")
        let bin = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".smux/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let dir = bin.path
        func put(_ name: String, _ text: String) throws { try text.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
        func get(_ name: String) -> String {
            ((try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try put("sm-session", """
        #!/bin/sh
        dir=$(dirname "$0")
        case "$1" in
        state) (while read l; do case "$l" in +*) : > "$dir/kick" ;; esac; done) <&0 & last=""; while true; do s=$(cat "$dir/ctl" 2>/dev/null); if [ -e "$dir/kick" ]; then rm -f "$dir/kick"; last=""; fi; if [ "$s" != "$last" ]; then printf '{"name":"qa","state":"%s","at":0}\\n' "$s"; last=$s; fi; sleep 0.1; done ;;
        screen) cat "$dir/screen" ;;
        attach) n=$(cat "$dir/count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$dir/count"; echo "$@" > "$dir/args";
          if [ "$n" -eq 3 ]; then
            while [ ! -e "$dir/allow-repaint" ]; do sleep 0.05; done
            if [ -e "$dir/blank-replacement" ]; then
              stty raw -echo
              : > "$dir/blank-listening"
              dd bs=1 count=1 of="$dir/first-key" 2>/dev/null
              printf 'first key processed\\r\\n'
              exec cat
            fi
          fi
          printf 'attached %s\\n' "$n"; exec cat ;;
        esac
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/sm-session")
        try put("ctl", "asleep")
        try put("screen", "LAST SCREEN of qa\r\n")
        if blankReplacement { try put("blank-replacement", "yes") }
        try? FileManager.default.removeItem(atPath: dir + "/count")
        defer {
            for name in ["sm-session", "ctl", "screen", "count", "args", "allow-repaint",
                         "blank-replacement", "blank-listening", "first-key"] {
                try? FileManager.default.removeItem(atPath: dir + "/" + name)
            }
        }

        func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return condition()
        }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let session = TerminalSession(name: "qa", workingDirectory: NSHomeDirectory(),
                                      attachment: .agent(name: "qa", host: PeerDirectory.shared.localHostName, agent: nil))
        let director = try XCTUnwrap(session.stageDirector)
        SessionStateHub.stopAll()   // 시험마다 가짜 세션 층이 바뀐다
        director.sessionLayer = dir + "/sm-session"
        let window = PresentedWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 160), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "sm — reconnect QA"
        if let theme = ProcessInfo.processInfo.environment["SM_RECONNECT_QA_THEME"] {
            window.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
            session.palette = theme == "light" ? .workspaceLight : .workspaceDark
        }
        window.contentView = NSHostingView(rootView: AgentTerminalView(session: session)
            .environmentObject(TerminalLayoutTransition()))
        if ProcessInfo.processInfo.environment["SM_RECONNECT_QA_DIR"] == nil {
            window.alphaValue = 0 // Exercise real PTYs without floating a test window over the desktop.
            window.orderBack(nil)
        } else {
            window.orderBack(nil)
        }
        defer { session.cleanup(force: true); window.close() }
        let stage = director.stage
        func capture(_ name: String) throws {
            guard !blankReplacement else { return }
            guard let path = ProcessInfo.processInfo.environment["SM_RECONNECT_QA_DIR"] else { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
            let createImage = unsafeBitCast(try XCTUnwrap(dlsym(handle, "CGWindowListCreateImage")), to: CreateImage.self)
            let image = try XCTUnwrap(createImage(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue())
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            let folder = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }

        // 1. 잠든 패널을 본다: 마지막 화면 + 막, 그 아래에서 깨우는 attach(--no-screen).
        _ = try XCTUnwrap(wait(5) { director.isActive } ? director : nil, "the presented SwiftUI host did not activate its stage")
        XCTAssertTrue(wait(5) { (stage.scene?.readText(lastLines: 5) ?? "").contains("LAST SCREEN") },
                      "the sleeping pane does not show its last screen")
        XCTAssertTrue(stage.isCovered)
        XCTAssertTrue(wait(5) { get("count") == "1" }, "looking at it did not open an attach to wake it")
        XCTAssertTrue(wait(2) { get("args").contains("--no-screen") }, get("args"))
        XCTAssertEqual(stage.look, .waking)
        // 깨는 동안 친 키는 붙잡힌다.
        window.makeFirstResponder(stage)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, characters: "z", charactersIgnoringModifiers: "z",
                                                 isARepeat: false, keyCode: 6))
        stage.keyDown(with: key)
        XCTAssertEqual(stage.heldKeyCount, 1)

        // 2. 준비됨 → 조용해지면 걷히고, 그 자리에서 입력을 받는다(붙잡은 키가 넘어간다).
        try put("ctl", "ready")
        XCTAssertTrue(wait(6) { !stage.isCovered }, "ready and quiet, but the veil stayed")
        XCTAssertTrue(session.terminalView === stage.live)
        XCTAssertTrue(wait(3) { (stage.live?.readText(lastLines: 5) ?? "").contains("z") }, "the key typed while waking was lost")

        // 3. 보는 중에 멈춤: 얼리고 키를 기다린다(저절로 깨우지 않는다).
        try put("ctl", "stopped")
        XCTAssertTrue(wait(3) { stage.isCovered && stage.look == .dimmed }, "stopped while shown, but not frozen")
        director.systemDidWake()
        director.reconnectNow()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(get("count"), "1", "a deliberate stop must not wake by itself")
        XCTAssertNil(session.terminalView)

        // Parking must not turn a deliberate stop into an implicit wake.
        director.park()
        director.begin()
        XCTAssertTrue(wait(4) { director.state == "stopped" && stage.look == .dimmed })
        XCTAssertNil(stage.live)
        XCTAssertEqual(get("count"), "1")

        // 4. 멈춘 막 아래에서 키 → 깨운다.
        stage.keyDown(with: key)
        director.apply("stopped") // A duplicate heartbeat must not undo the explicit wake.
        XCTAssertTrue(wait(3) { get("count") == "2" }, "a key in the stopped pane did not wake it")
        XCTAssertEqual(stage.look, .waking)
        try put("ctl", "ready")
        XCTAssertTrue(wait(6) { !stage.isCovered })

        // 5. attach가 밖에서 끊김(ssh 등): 마지막 화면을 둔 채 다시 붙는다.
        let old = try XCTUnwrap(stage.live)
        XCTAssertTrue(window.makeFirstResponder(old))
        try capture("01-before-disconnect")
        let pid = try XCTUnwrap(old.foregroundProcessIdentifier)
        kill(pid, SIGKILL)
        XCTAssertTrue(wait(3) { session.isReconnecting }, "a cut attach did not start reconnecting")
        // The stage retains the old frame; AgentTerminalView overlays the status.
        XCTAssertTrue(stage.isCovered)
        XCTAssertEqual(stage.look, .waking)
        XCTAssertTrue(stage.scene === old)
        XCTAssertTrue(window.firstResponder === stage)
        XCTAssertFalse(session.acceptsInput)
        director.apply("ready")
        director.apply("ready")
        XCTAssertNil(stage.live, "ready heartbeats must not bypass reconnect backoff")
        let retryAt = ProcessInfo.processInfo.systemUptime
        if blankReplacement {
            director.systemDidWake()
            director.reconnectNow()
            director.reconnectNow()
        }
        XCTAssertTrue(wait(8) { get("count") == "3" }, "it did not attach again")
        let retrySeconds = ProcessInfo.processInfo.systemUptime - retryAt
        if !blankReplacement { XCTAssertLessThan(retrySeconds, 2, "first retry waited for offline backoff") }
        let candidate = try XCTUnwrap(stage.live)
        director.apply("ready")
        director.systemDidWake()
        director.reconnectNow()
        XCTAssertTrue(stage.live === candidate, "retry and wake cannot replace an in-flight candidate")
        XCTAssertTrue(stage.scene === old)
        XCTAssertNil(session.terminalView, "the in-flight connection must not be published as live")
        stage.keyDown(with: key)
        XCTAssertEqual(stage.heldKeyCount, 1)
        XCTAssertFalse((candidate.readText(lastLines: 5) ?? "").contains("z"))
        try capture("02-reconnecting")
        XCTAssertEqual(candidate.layer?.opacity, 0, "provisional text must not show through the previous grid")
        let repaintAt = ProcessInfo.processInfo.systemUptime
        try put("allow-repaint", "yes")
        if blankReplacement {
            XCTAssertTrue(wait(3) { FileManager.default.fileExists(atPath: dir + "/blank-listening") })
            XCTAssertTrue(stage.scene === old)
            XCTAssertTrue((candidate.readText(lastLines: 5) ?? "").isEmpty)
            XCTAssertEqual(get("first-key"), "", "the still-covered replacement must not receive the held key yet")
        }
        XCTAssertTrue(wait(6) { !stage.isCovered && !session.isReconnecting },
                      "a ready but blank replacement must not wait indefinitely for output")
        XCTAssertEqual(candidate.layer?.opacity, 1)
        XCTAssertNil(stage.scene)
        print("PROBE repaint-to-live blank=\(blankReplacement) \(ProcessInfo.processInfo.systemUptime - repaintAt)s")
        let recoveredSeconds = ProcessInfo.processInfo.systemUptime - retryAt
        print("attach QA blank=\(blankReplacement) retry=\(retrySeconds)s revealed=\(recoveredSeconds)s")
        XCTAssertLessThan(recoveredSeconds, 5, "waiting for input on an already-ready terminal")
        XCTAssertTrue(session.terminalView === candidate)
        XCTAssertTrue(window.firstResponder === candidate)
        if blankReplacement {
            XCTAssertTrue(wait(3) { get("first-key") == "z" })
            XCTAssertTrue(wait(3) { (candidate.readText(lastLines: 5) ?? "").contains("first key processed") })
        } else {
            XCTAssertTrue(wait(3) { (candidate.readText(lastLines: 5) ?? "").contains("z") })
        }
        XCTAssertEqual(get("count"), "3")
        XCTAssertNil(stage.caption)
        try capture("03-recovered")

        // 6. 오래 가려졌다(내림) 다시 봄: 얼린 화면 위에서 즉시 빛이 돌고, 붙는 대로 키를 받는다.
        director.park()
        XCTAssertTrue(stage.isCovered)
        XCTAssertEqual(stage.look, .clear, "a parked pane keeps its frame without a veil")
        XCTAssertNil(session.terminalView)
        // 창이 다시 보였다(가림이 걷힘 등) — 화면 갱신 없이도 다시 붙는다.
        session.resumeIfParked()
        XCTAssertEqual(stage.look, .waking, "even a fast reattach must start the edge light immediately")
        XCTAssertTrue(wait(5) { get("count") == "4" }, "showing it again did not attach")
        XCTAssertTrue(wait(6) { !stage.isCovered }, "it did not lift after attaching again")
    }

    /// 세션 층 파일이 잠깐 없을 때(배포 중) 보인 패널: 상태 스트림을 다시 시도해, 파일이 돌아오면 저절로 깨어난다.
    /// 전에는 한 번 실패하면 켜진 채 아무것도 듣지 않아 앱을 다시 켤 때까지 빈 패널이었다(11/01 sm-front).
    func testAShownPaneRetriesWhenTheSessionLayerIsMissingForAMoment() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        try XCTSkipIf(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL == realHome.standardizedFileURL,
                      "run through scripts/test-isolated.sh")
        // attach도 ~/.smux/bin/sm-session을 부르므로 같은 자리(격리된 홈)에 가짜를 둔다 — 처음엔 없다.
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".smux/bin").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: dir + "/sm-session")
        defer { try? FileManager.default.removeItem(atPath: dir + "/sm-session") }
        func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return condition()
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let session = TerminalSession(name: "qa", workingDirectory: NSHomeDirectory(),
                                      attachment: .agent(name: "qa", host: "mac", agent: nil))
        let director = try XCTUnwrap(session.stageDirector)
        SessionStateHub.stopAll()   // 시험마다 가짜 세션 층이 바뀐다
        director.sessionLayer = dir + "/sm-session"
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 160), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        window.contentView = host
        window.orderFrontRegardless()
        host.showStage(director.stage)
        defer { session.cleanup(force: true); window.close() }

        director.begin()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        try """
        #!/bin/sh
        case "$1" in
        state) while read l; do case "$l" in +*) printf '{"name":"qa","state":"ready","at":0}\\n' ;; esac; done ;;
        screen) printf 'LAST\\r\\n' ;;
        attach) printf 'attached\\n'; exec cat ;;
        esac
        """.write(toFile: dir + "/sm-session", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/sm-session")
        XCTAssertTrue(wait(8) { !director.stage.isCovered && director.stage.live != nil },
                      "the layer came back but the pane never attached")
    }

    /// 끝남 알림이 오지 않은 채 attach가 죽었다(11/04 flat ops-lead, 가려진 탭): 다음 상태 줄(하트비트)에서 알아채고
    /// 다시 붙는다. 전에는 stage.live가 죽은 표면을 쥔 채라 ready가 와도 아무도 다시 붙지 않았다.
    func testADeadAttachWhoseExitWasNeverReportedComesBackOnTheNextHeartbeat() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        try XCTSkipIf(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL == realHome.standardizedFileURL,
                      "run through scripts/test-isolated.sh")
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".smux/bin").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { for name in ["sm-session", "count"] { try? FileManager.default.removeItem(atPath: dir + "/" + name) } }
        try """
        #!/bin/sh
        dir=$(dirname "$0")
        case "$1" in
        state) while true; do printf '{"name":"qa","state":"ready","at":0}\\n'; sleep 1; done ;;
        screen) printf 'LAST\\r\\n' ;;
        attach) n=$(cat "$dir/count" 2>/dev/null || echo 0); n=$((n+1)); echo $n > "$dir/count"; printf 'attached %s\\n' "$n"; exec cat ;;
        esac
        """.write(toFile: dir + "/sm-session", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/sm-session")
        func count() -> String {
            ((try? String(contentsOfFile: dir + "/count", encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return condition()
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let session = TerminalSession(name: "qa", workingDirectory: NSHomeDirectory(),
                                      attachment: .agent(name: "qa", host: "mac", agent: nil))
        let director = try XCTUnwrap(session.stageDirector)
        SessionStateHub.stopAll()   // 시험마다 가짜 세션 층이 바뀐다
        director.sessionLayer = dir + "/sm-session"
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 160), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        window.contentView = host
        window.orderFrontRegardless()
        host.showStage(director.stage)
        defer { session.cleanup(force: true); window.close() }

        director.begin()
        XCTAssertTrue(wait(6) { count() == "1" && director.stage.live != nil })
        let live = try XCTUnwrap(director.stage.live)
        live.onExit = nil                      // the exit report never arrives
        let pid = try XCTUnwrap(live.foregroundProcessIdentifier)
        kill(pid, SIGKILL)
        XCTAssertTrue(wait(10) { count() == "2" }, "the dead attach was never noticed")
    }

    /// 재생된 출력 속 옛 터미널 질의(DA·DSR·OSC 11)에 새 터미널이 답하면 그 답이 attach의 입력(= 에이전트 입력)으로
    /// 간다(11/05 SEOL "다시 연결할 때 오류 코드 같은 게"). 실제 libghostty가 그렇게 하는지 잰다 — 고치기 전 기준선.
    func testReplayedTerminalQueriesAreAnsweredIntoTheAgentsInput() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        try XCTSkipIf(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL == realHome.standardizedFileURL,
                      "run through scripts/test-isolated.sh")
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".smux/bin").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { for name in ["sm-session", "input"] { try? FileManager.default.removeItem(atPath: dir + "/" + name) } }
        // attach "replays" a screen with the queries an agent once sent, then records whatever comes back as input.
        try """
        #!/bin/sh
        dir=$(dirname "$0")
        case "$1" in
        state) while true; do printf '{"name":"qa","state":"ready","at":0}\\n'; sleep 1; done ;;
        screen) printf 'LAST\\r\\n' ;;
        attach) stty raw -echo 2>/dev/null; if [ -n "$SM_REPLAY_FILE" ]; then cat "$SM_REPLAY_FILE"; else printf 'old output\\r\\n\\033[c\\033[6n\\033]11;?\\007more output\\r\\n'; fi; exec cat > "$dir/input" ;;
        esac
        """.write(toFile: dir + "/sm-session", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir + "/sm-session")
        func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return condition()
        }
        func input() -> String { (try? String(contentsOfFile: dir + "/input", encoding: .utf8)) ?? "" }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let session = TerminalSession(name: "qa", workingDirectory: NSHomeDirectory(),
                                      attachment: .agent(name: "qa", host: "mac", agent: nil))
        let director = try XCTUnwrap(session.stageDirector)
        SessionStateHub.stopAll()   // 시험마다 가짜 세션 층이 바뀐다
        director.sessionLayer = dir + "/sm-session"
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 160), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 480, height: 160))
        window.contentView = host
        window.orderFrontRegardless()
        host.showStage(director.stage)
        defer { session.cleanup(force: true); window.close() }
        director.begin()
        // SM_REPLAY_FILE: what a holder actually sends on reattach. A current-screen holder sends no old queries, so
        // nothing may come back as input, and the screen must show its content.
        if let replay = ProcessInfo.processInfo.environment["SM_REPLAY_FILE"], !replay.isEmpty {
            XCTAssertTrue(wait(6) { (director.stage.live?.readText(lastLines: 40) ?? "").contains(ProcessInfo.processInfo.environment["SM_REPLAY_EXPECT"] ?? "CURRENT SCREEN") },
                          "the replayed screen did not show")
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            print("REPLAY-SCREEN:", (director.stage.live?.readText(lastLines: 5) ?? "").replacingOccurrences(of: "\n", with: "⏎"))
            XCTAssertEqual(input(), "", "the reattach output made the terminal answer into the agent's input")
            return
        }
        _ = wait(6) { input().contains("R") && input().contains("c") }
        let got = input()
        print("REPLAY-QUERY-ANSWERS:", got.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? String(format: "\\x%02x", $0.value) : String($0) }.joined())
        XCTAssertTrue(got.contains("\u{1b}[?"), "DA was not answered into the input")
        XCTAssertTrue(got.contains("R"), "DSR was not answered into the input")
    }
}
