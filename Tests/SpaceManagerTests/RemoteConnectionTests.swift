import AppKit
import XCTest
@testable import SpaceManager

/// 세션 패널의 attach나 원격 셸의 ssh가 끊겼을 때: 화면은 유지하고 상태만 바뀐다. 직접 끝낸 셸은 끝난 대로 둔다.
final class RemoteConnectionTests: XCTestCase {
    private func agentPane() -> TerminalSession {
        TerminalSession(name: "flat-main", workingDirectory: "/tmp",
                        attachment: .agent(name: "flat-main", host: "arch", agent: nil))
    }

    func testDroppedAttachKeepsTerminalAndBlocksStaleInput() {
        let session = agentPane()
        defer { session.cleanup() }
        session.handleExit(exitCode: 255, connectedFor: 120)

        XCTAssertTrue(session.isReconnecting)
        XCTAssertNil(session.startError, "오류 화면이 터미널을 대체하면 끊기기 전 화면이 사라진다")
        XCTAssertFalse(session.acceptsInput, "얼어 있는 화면에 친 키가 재연결 뒤 원격으로 쏟아지면 안 된다")

        session.connectionResumed()

        XCTAssertFalse(session.isReconnecting)
        XCTAssertTrue(session.acceptsInput)
    }

    /// 원격 셸의 ssh가 끊기면(255) 다시 붙는다. 셸을 직접 끝냈거나(0) 로컬 셸이면 그대로 둔다.
    /// 배치의 빈 셸 패널은 세션 층이 쥔 셸에 붙는다(12/06): 끊겨도 다시 붙고, 그 패널이 더는 셸 패널이 아니라는
    /// 답(3)에만 멈춘다. 명령은 패널과 "워크스페이스@기기"를 넘긴다.
    func testLayoutShellPaneAttachesTheSessionLayersShell() {
        let pane = TerminalAttachment.paneShell(pane: "p-0123456789abcdef", workspace: "kmong", host: "arch")
        XCTAssertEqual(pane.command(),
                       "exec '" + SessionLayer.executable + "' attach --pane-shell 'p-0123456789abcdef' --ws 'kmong@arch'")
        XCTAssertTrue(pane.command(recordingExitTo: "/tmp/sm-exit-y")!.hasSuffix("; exit \"$code\""))
        for code: Int32 in [0, 1, 255] {
            XCTAssertTrue(TerminalSession.reconnects(attachment: pane, remoteHost: nil, exitCode: code), "exit \(code)")
        }
        XCTAssertFalse(TerminalSession.reconnects(attachment: pane, remoteHost: nil, exitCode: TerminalAttachment.paneGone))
        XCTAssertTrue(LayoutTerminals.isShellPane(.init(session: nil, shell: true)))
        XCTAssertFalse(LayoutTerminals.isShellPane(.init(session: "lead", shell: false)))
        XCTAssertFalse(LayoutTerminals.isShellPane(.init(session: nil, shell: false, tmuxPane: "%3")))
    }

    func testDroppedRemoteShellReconnectsButAnEndedShellStays() {
        let dropped = TerminalSession(name: "shell@arch", workingDirectory: "/tmp", remoteHost: "arch")
        defer { dropped.cleanup() }
        dropped.handleExit(exitCode: 255, connectedFor: 300)
        XCTAssertTrue(dropped.isReconnecting)
        XCTAssertFalse(dropped.acceptsInput)

        let exited = TerminalSession(name: "shell@arch", workingDirectory: "/tmp", remoteHost: "arch")
        defer { exited.cleanup() }
        exited.handleExit(exitCode: 0, connectedFor: 300)
        XCTAssertFalse(exited.isReconnecting)

        let local = TerminalSession(name: "zsh", workingDirectory: "/tmp")
        defer { local.cleanup() }
        local.handleExit(exitCode: 255, connectedFor: 300)
        XCTAssertFalse(local.isReconnecting)
    }

    func testCleanupClearsReconnect() {
        let session = agentPane()
        session.handleExit(exitCode: 255, connectedFor: 1)
        session.cleanup()
        XCTAssertFalse(session.isReconnecting)
    }

    /// 세션 패널은 세션 층에 붙고, 원격 셸 패널은 그 기기의 작업 폴더에서 셸을 띄우고, 로컬 셸은 로그인 셸 그대로.
    func testLaunchArgumentsPerAttachment() {
        let agent = TerminalSession.launchArguments(attachment: .agent(name: "flat-main", host: "arch", agent: nil),
                                                    remoteHost: nil, workingDirectory: "/tmp")
        XCTAssertEqual(agent.first, "-lc")
        XCTAssertTrue(agent[1].contains("sm-session' attach 'flat-main@arch'"), agent[1])

        let remote = TerminalSession.launchArguments(attachment: .shell, remoteHost: "arch",
                                                     workingDirectory: NSHomeDirectory() + "/myworld/flat")
        XCTAssertEqual(remote.first, "-lc")
        XCTAssertTrue(remote[1].hasPrefix("exec ssh -t "), remote[1])
        XCTAssertTrue(remote[1].contains("-o ControlPath=none"), "공유 연결을 타면 다시 붙을 때 마스터 다툼 경고가 패널에 찍힌다")
        XCTAssertTrue(remote[1].contains("myworld/flat"), remote[1])

        // 패널이 종료 코드를 적게 하면 원격 셸도 ssh의 코드를 남긴다 — 끊긴 것(255)을 가르는 근거다.
        let recorded = TerminalSession.launchArguments(attachment: .shell, remoteHost: "arch",
                                                       workingDirectory: "/tmp", exitStatusPath: "/tmp/sm-exit-x")
        XCTAssertTrue(recorded[1].hasPrefix("ssh -t "), recorded[1])
        XCTAssertTrue(recorded[1].hasSuffix("; code=$?; printf '%s' \"$code\" > '/tmp/sm-exit-x'; exit \"$code\""), recorded[1])

        XCTAssertEqual(TerminalSession.launchArguments(attachment: .shell, remoteHost: nil, workingDirectory: "/tmp"), [])
    }

    func testRemoteDirectoryMovesHomePathsToTheRemoteHome() {
        XCTAssertEqual(RemoteShell.directory(forLocalPath: "/Users/me/proj", localHome: "/Users/me"), .relativeToHome("proj"))
        XCTAssertEqual(RemoteShell.directory(forLocalPath: "/Users/me", localHome: "/Users/me/"), .relativeToHome(""))
        XCTAssertEqual(RemoteShell.directory(forLocalPath: "/srv/x", localHome: "/Users/me"), .absolute("/srv/x"))
        XCTAssertEqual(RemoteShell.Directory.relativeToHome("a b").shellExpression, "\"$HOME/\"'a b'")
    }
}
