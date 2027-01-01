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

    @MainActor private func run(_ script: String, until done: @escaping ([PeerListing], Int) -> Bool) async throws -> ([PeerListing], Int) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("peer-\(UUID().uuidString)")
        try ("#!/bin/sh\n" + script).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }
        var heard: [PeerListing] = [], unavailable = 0
        let stream = PeerStream(command: [file.path], onListing: { heard.append($0) }, onUnavailable: { unavailable += 1 })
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
}
