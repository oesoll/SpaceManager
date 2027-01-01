import XCTest
@testable import SpaceManager

final class PeerStreamTests: XCTestCase {
    private func change(_ json: String) throws -> PeerChange { try JSONDecoder().decode(PeerChange.self, from: Data(json.utf8)) }
    private func row(_ id: String, _ state: String, host: String = "mac") -> String {
        #"{"id":"\#(id)","name":"\#(id)","kind":"codex","host":"\#(host)","target":"","state":"\#(state)","since":1}"#
    }

    func testOnlyWhatChangedMovesTheList() throws {
        var roster = PeerRoster()
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"g","seq":1,"reset":true,"peers":[\#(row("a", "idle")),\#(row("b", "idle"))],"removed":[]}"#)), .changed)
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"g","seq":2,"reset":false,"peers":[],"removed":[]}"#)), .same, "an empty line only says it is alive")
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"g","seq":3,"reset":false,"peers":[\#(row("a", "working")),\#(row("c", "idle"))],"removed":["b"]}"#)), .changed)
        XCTAssertEqual(roster.listing.peers.map(\.id), ["a", "c"])
        XCTAssertEqual(roster.listing.peers[0].state, .working)
    }

    func testAMissedLineOrAnotherGenerationStartsOver() throws {
        var roster = PeerRoster()
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"g","seq":2,"reset":false,"peers":[],"removed":[]}"#)), .gap)
        _ = roster.take(try change(#"{"host":"mac","generation":"g","seq":1,"reset":true,"peers":[],"removed":[]}"#))
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"g","seq":3,"reset":false,"peers":[],"removed":[]}"#)), .gap)
        XCTAssertEqual(roster.take(try change(#"{"host":"mac","generation":"h","seq":2,"reset":false,"peers":[],"removed":[]}"#)), .gap)
    }

    func testAMachineThatLeftKeepsItsRowsDimmedUntilItIsBack() throws {
        var roster = PeerRoster()
        let directory = PeerDirectory(command: [], localHost: "mac")
        _ = roster.take(try change(#"{"host":"mac","generation":"g","seq":1,"reset":true,"peers":[\#(row("a", "idle"))],"removed":[]}"#))
        _ = roster.take(try change(#"{"host":"far","generation":"f","seq":1,"reset":true,"peers":[\#(row("z", "idle", host: "far"))],"removed":[]}"#))
        directory.apply(roster.listing)
        XCTAssertEqual(roster.take(try change(#"{"host":"far","down":"no answer"}"#)), .changed)
        XCTAssertEqual(roster.take(try change(#"{"host":"far","down":"no answer"}"#)), .same)
        directory.apply(roster.listing)
        XCTAssertEqual(directory.agents.map(\.isStale), [false, true])
        XCTAssertEqual(directory.unreachable, ["no answer"])
        _ = roster.take(try change(#"{"host":"far","generation":"f2","seq":1,"reset":true,"peers":[\#(row("z", "working", host: "far"))],"removed":[]}"#))
        directory.apply(roster.listing)
        XCTAssertEqual(directory.agents.map(\.isStale), [false, false])
        XCTAssertEqual(directory.unreachable, [])
    }

    func testEmptyMachineIsNotConfusedWithAnUnreachableOne() throws {
        let directory = PeerDirectory(command: [], localHost: "local")
        var roster = PeerRoster()
        for host in ["one", "two"] {
            _ = roster.take(try change(#"{"host":"\#(host)","generation":"g","seq":1,"reset":true,"peers":[\#(row(host, "idle", host: host))]}"#))
        }
        directory.apply(roster.listing)
        _ = roster.take(try change(#"{"host":"two","down":"no reply"}"#))
        _ = roster.take(try change(#"{"host":"one","generation":"g","seq":2,"removed":["one"]}"#))
        directory.apply(roster.listing)
        XCTAssertEqual(directory.agents.map(\.host), ["two"])
        XCTAssertTrue(directory.agents[0].isStale)
        _ = roster.take(try change(#"{"host":"two","generation":"g2","seq":1,"reset":true,"peers":[]}"#))
        directory.apply(roster.listing)
        XCTAssertTrue(directory.agents.isEmpty)
    }

    func testReconnectKeepsPendingAndDownHostsButDropsUnreportedOnes() throws {
        let directory = PeerDirectory(command: [], localHost: "local")
        let hosts = ["one", "two"]
        var roster = PeerRoster()
        for host in hosts {
            _ = roster.take(try change(#"{"host":"\#(host)","generation":"g","seq":1,"reset":true,"peers":[\#(row(host, "idle", host: host))]}"#))
        }
        directory.apply(roster.listing)
        roster = PeerRoster(previousHosts: Set(hosts))
        _ = roster.take(try change(#"{"host":"local","generation":"g","seq":1,"reset":true,"peers":[]}"#))
        directory.apply(roster.listing)
        XCTAssertEqual(directory.agents.map(\.isStale), [true, true])
        _ = roster.take(try change(#"{"host":"two","down":"lost"}"#))
        XCTAssertTrue(roster.finishInitialSnapshot())
        directory.apply(roster.listing)
        XCTAssertEqual(directory.agents.map(\.host), ["two"])
        XCTAssertEqual(directory.unreachable, ["lost"])
    }

    @MainActor private func run(_ script: String, hostLimit: TimeInterval = 65, retryDelay: TimeInterval = 1,
                                until done: @escaping ([PeerListing], Int) -> Bool) async throws -> ([PeerListing], Int) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("peer-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + script).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }
        var heard: [PeerListing] = [], unavailable = 0
        let stream = PeerStream(command: [file.path], hostLimit: hostLimit, retryDelay: retryDelay,
                                onListing: { heard.append($0) }, onUnavailable: { unavailable += 1 })
        stream.start()
        for _ in 0..<80 where !done(heard, unavailable) { try await Task.sleep(nanoseconds: 50_000_000) }
        stream.stop()
        return (heard, unavailable)
    }

    func testReadsALiveProcessAndAsksAgainAfterItBreaks() async throws {
        let first = #"{"host":"mac","generation":"g","seq":1,"reset":true,"peers":[\#(row("a", "idle"))],"removed":[]}"#
        let (heard, unavailable) = try await run("echo '\(first)'; sleep 0.4") { heard, _ in heard.count >= 2 }
        XCTAssertGreaterThanOrEqual(heard.count, 2, "it ended after a good line, so it is started again")
        XCTAssertEqual(heard[0].peers.map(\.id), ["a"])
        XCTAssertEqual(unavailable, 0)
    }

    func testAnOlderPeerIsReadTheOldWay() async throws {
        let (heard, unavailable) = try await run("echo '{\"peers\": [], \"hidden\": 0}'") { _, unavailable in unavailable > 0 }
        XCTAssertEqual(unavailable, 1)
        XCTAssertTrue(heard.isEmpty)
    }

    func testRepeatedDisconnectsAfterOneResetFallBack() async throws {
        let script = #"echo '{"host":"local","generation":"g","seq":1,"reset":true,"peers":[]}'; sleep 0.06"#
        let (_, unavailable) = try await run(script, retryDelay: 0.01) { _, failures in failures > 0 }
        XCTAssertEqual(unavailable, 1)
    }

    func testOneSilentMachineCannotHideBehindOtherHeartbeats() async throws {
        let script = """
        echo '{"host":"quiet","generation":"g","seq":1,"reset":true,"peers":[]}'
        echo '{"host":"busy","generation":"g","seq":1,"reset":true,"peers":[]}'
        i=2
        while [ "$i" -lt 50 ]; do
          sleep 0.08
          printf '{"host":"busy","generation":"g","seq":%s}\\n' "$i"
          i=$((i+1))
        done
        """
        let (heard, _) = try await run(script, hostLimit: 0.4, retryDelay: 0.01) { rows, _ in rows.count > 1 }
        XCTAssertGreaterThanOrEqual(heard.count, 2)
    }

    @MainActor func testMissingExecutableFallsBackImmediately() {
        var failures = 0
        let stream = PeerStream(command: ["/missing-\(UUID())"], onListing: { _ in XCTFail() }, onUnavailable: { failures += 1 })
        stream.start()
        XCTAssertFalse(stream.isRunning)
        XCTAssertEqual(failures, 1)
    }

    @MainActor func testUnavailableWatchDisplaysThePolledList() async throws {
        let snapshot = #"{"peers":[\#(row("polled", "idle", host: "local"))]}"#
        for watch in [["/missing-\(UUID())"], ["/bin/echo", #"{"peers":[]}"#]] {
            let directory = PeerDirectory(command: ["/bin/echo", snapshot], localHost: "local", watchCommand: watch)
            directory.setVisible(true)
            defer { directory.setVisible(false) }
            for _ in 0..<80 where directory.agents.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
            XCTAssertEqual(directory.agents.map(\.id), ["polled"])
        }
    }

    @MainActor func testLateSnapshotDoesNotReplaceStream() async throws {
        let old = #"{"peers":[\#(row("old", "idle", host: "local"))]}"#
        let fresh = #"{"host":"local","generation":"g","seq":1,"reset":true,"peers":[\#(row("new", "idle", host: "local"))]}"#
        let directory = PeerDirectory(command: ["/bin/sh", "-c", "sleep 1; echo '\(old)'"], localHost: "local",
                                      watchCommand: ["/bin/sh", "-c", "echo '\(fresh)'; sleep 2"])
        directory.refresh()
        directory.setVisible(true)
        defer { directory.setVisible(false) }
        try await Task.sleep(nanoseconds: 1_400_000_000)
        XCTAssertEqual(directory.agents.map(\.id), ["new"])
    }
}
