import AppKit
import XCTest
@testable import GhosttyTerminal
@testable import SpaceManager

/// 다른 기기의 에이전트 패널이 ssh가 끊긴 뒤(255) 다시 붙는가. 맥을 오래 덮었다 열면 아치 패널이 끊긴 채로
/// 남았다(10/31) — 다시 붙기 규칙이 옛 tmux 탭만 보고 있었다. 실제 ssh는 다른 앱과 공유 연결이라 끊지 않고,
/// 격리된 홈에 가짜 sm-session을 둔다: 처음엔 1초 뒤 255로 끝나고, 그다음부터는 붙어 있는다.
@MainActor
final class AgentPaneReconnectTests: XCTestCase {
    func testRemotePaneReattachesAfterSshDrops() throws {
        try reattaches(host: "arch-elsewhere", firstExit: 255, blankReplacement: true)
    }

    /// 이 맥의 세션 패널도 attach가 끝나면 다시 붙는다. SEOL이 쿼타 때문에 세션을 껐다 되살렸는데 sm 창이
    /// 죽어 있었다(11/01) — attach가 죽은 패널을 다시 띄우지 않았다.
    func testLocalPaneReattachesAfterItsAttachEnds() throws {
        try reattaches(host: PeerDirectory.shared.localHostName, firstExit: 0)
    }

    private func reattaches(host: String, firstExit: Int32, blankReplacement: Bool = false) throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SM_CAPTURE"] == "1", "set SM_CAPTURE=1")
        let realHome = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        try XCTSkipIf(URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL == realHome.standardizedFileURL,
                      "run through scripts/test-isolated.sh")
        let bin = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".smux/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("sm-session")
        let count = bin.appendingPathComponent("attach-count")
        let input = bin.appendingPathComponent("first-key")
        try? FileManager.default.removeItem(at: count)
        try """
        #!/bin/sh
        n=$(cat '\(count.path)' 2>/dev/null || echo 0); n=$((n+1)); echo $n > '\(count.path)'
        if [ "$n" -eq 1 ]; then printf 'first\\n'; sleep 1; exit \(firstExit); fi
        if [ '\(blankReplacement ? "yes" : "no")' = yes ]; then
          stty raw -echo
          dd bs=1 count=1 of='\(input.path)' 2>/dev/null
          printf 'again %s\\n' "$n"
          exec cat
        fi
        printf 'again %s\\n' "$n"; exec sleep 60
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        defer {
            for file in [fake, count, input] { try? FileManager.default.removeItem(at: file) }
        }
        func attaches() -> Int { Int(((try? String(contentsOf: count, encoding: .utf8)) ?? "0").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let session = TerminalSession(name: "qa", workingDirectory: NSHomeDirectory(),
                                      attachment: .agent(name: "qa", host: host, agent: nil))
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 400, height: 120), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        window.contentView = host
        window.orderFrontRegardless()
        let old = session.getOrCreateTerminal()
        host.show(old)
        defer { session.cleanup(force: true); window.close() }

        func wait(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            return condition()
        }
        XCTAssertTrue(wait(5) { attaches() >= 1 }, "the pane never attached")
        XCTAssertTrue(wait(5) { session.isReconnecting }, "the attach ended (\(firstExit)) but the pane did not start reconnecting")
        // A detached legacy host can lose its frame before retry. The
        // replacement must still be able to launch offscreen.
        if blankReplacement { old.removeFromSuperview(); old.frame = .zero }
        XCTAssertTrue(wait(10) { attaches() >= 2 }, "the pane did not attach again")
        XCTAssertTrue(wait(5) { !session.isReconnecting }, "the new connection was never taken")
        let replacement = try XCTUnwrap(session.terminalView)
        XCTAssertFalse(replacement === old)
        if blankReplacement {
            XCTAssertTrue((replacement.readText(lastLines: 5) ?? "").isEmpty)
            host.show(replacement)
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     characters: "z", charactersIgnoringModifiers: "z",
                                                     isARepeat: false, keyCode: 6))
            replacement.keyDown(with: key)
            XCTAssertTrue(wait(3) { (try? String(contentsOf: input, encoding: .utf8)) == "z" })
        }
        XCTAssertTrue(wait(3) { (session.terminalView?.readText(lastLines: 5) ?? "").contains("again") },
                      "the shown terminal is not the new connection")
    }
}
