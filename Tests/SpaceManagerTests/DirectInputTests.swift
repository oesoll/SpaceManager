#if SEOL_DIRECT_INPUT
import AppKit
import XCTest
@testable import SpaceManager

@MainActor final class DirectInputTests: XCTestCase {
    func testReadyLocalPaneParksAndRejoinsWithoutAnAttachProcess() throws {
        let holder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("hold/target/release/peer-hold")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: holder.path), "build peer-hold first")
        let root = URL(fileURLWithPath: "/tmp/sm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // libghostty keeps the process environment from initialization. Mutating it
        // here invalidates the next terminal's environment. Use the isolated home.
        let home = FileManager.default.homeDirectoryForCurrentUser
        try XCTSkipIf(home.path == String(cString: getpwuid(getuid())!.pointee.pw_dir)
            || ProcessInfo.processInfo.environment["SM_STATE"] != nil, "use scripts/test-isolated.sh")
        let sessions = home.appendingPathComponent(".smux/state/sm/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let socket = root.appendingPathComponent("h.sock").path
        let task = Process(), pipe = Pipe()
        task.executableURL = holder
        task.arguments = ["start", "--sock", socket, "--", "/bin/sh", "-c", #"echo READY; while read s; do printf '\033[2J\033[HHEADER\033[37;1HGOT-%s\033[38;1HINPUT>\033[39;1HFOOTER' "$s"; done"#]
        task.standardOutput = pipe
        try task.run()
        let info = try XCTUnwrap(try JSONSerialization.jsonObject(with: pipe.fileHandleForReading.readDataToEndOfFile()) as? [String: Any])
        task.waitUntilExit()
        let child = Int32(try XCTUnwrap(info["child"] as? Int))
        let owner = Int32(try XCTUnwrap(info["holder"] as? Int))
        defer { kill(child, SIGKILL); kill(owner, SIGKILL) }
        let name = "direct-test-" + UUID().uuidString.lowercased()
        let record = sessions.appendingPathComponent("\(name).json")
        defer { try? FileManager.default.removeItem(at: record) }
        try JSONSerialization.data(withJSONObject: ["name":name, "hold":socket])
            .write(to: record)
        let script = root.appendingPathComponent("state")
        try """
        #!/bin/sh
        while read line; do case "$line" in +*) echo '{"name":"\(name)","state":"ready"}' ;; esac; done
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o755], ofItemAtPath: script.path)
        _ = NSApplication.shared
        let session = TerminalSession(name: name, workingDirectory: root.path,
             attachment: .agent(name: name, host: PeerDirectory.shared.localHostName, agent: nil))
        let director = try XCTUnwrap(session.stageDirector)
        director.sessionLayer = script.path
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = TerminalHostView(frame: window.contentView!.bounds)
        window.contentView = host
        window.orderBack(nil)
        host.showStage(director.stage)
        defer { session.cleanup(force: true); SessionStateHub.stopAll(); window.close() }
        func wait(_ condition: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(5)
            while !condition() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return condition()
        }
        for word in ["one", "two"] {
            director.begin()
            XCTAssertTrue(wait { director.stage.live?.launch.adopted != nil && !director.stage.isCovered })
            let view = try XCTUnwrap(director.stage.live)
            XCTAssertNil(view.launch.command)
            if word == "two" {
                // Check at reveal, before a key or scroll can repair the screen.
                let text = try XCTUnwrap(view.readText(lastLines: 42))
                XCTAssertTrue(text.hasSuffix("GOT-one\nINPUT>\nFOOTER"), text)
            }
            XCTAssertTrue(view.write(Data((word + "\r").utf8)))
            XCTAssertTrue(wait { view.readText(lastLines: 42)?.contains("GOT-" + word) == true })
            director.park()
            XCTAssertTrue(wait { view.processHasExited })
            XCTAssertEqual(kill(child, 0), 0)
        }
    }
}
#endif
