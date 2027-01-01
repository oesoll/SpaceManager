import XCTest
@testable import SpaceManager

final class TerminalFrameGateTests: XCTestCase {
    typealias Frame = TerminalFrameGate.Frame
    private let old = Frame(columns: 90, rows: 24, text: "one\ntwo")

    func testOnlyIdenticalContentAndGridCanBypassSettling() {
        var gate = TerminalFrameGate(previous: old, blankTimeout: 1)
        XCTAssertEqual(gate.inspect(old, elapsed: 0.01), .identical)
        let wider = Frame(columns: 120, rows: 24, text: old.text)
        XCTAssertEqual(gate.inspect(wider, elapsed: 0.02), .wait)
        XCTAssertEqual(gate.inspect(wider, elapsed: 0.06), .wait)
        XCTAssertEqual(gate.inspect(wider, elapsed: 0.13), .changed)
    }

    func testProgressDoesNotHoldInputForeverButClearingRestartsTheWait() {
        var gate = TerminalFrameGate(previous: old, blankTimeout: 30)
        func row(_ value: String) -> Frame { Frame(columns: 90, rows: 24, text: value) }
        XCTAssertEqual(gate.inspect(row("partial"), elapsed: 0.02), .wait)
        XCTAssertEqual(gate.inspect(row(""), elapsed: 0.4), .wait)
        XCTAssertEqual(gate.inspect(row("next"), elapsed: 0.6), .wait)
        XCTAssertEqual(gate.inspect(row("busy"), elapsed: 0.95), .wait)
        XCTAssertEqual(gate.inspect(row("spinner"), elapsed: 1.1), .changed)
    }

    func testBlankAllowanceRequiresAnActualGrid() {
        let empty = Frame(columns: 90, rows: 24, text: "")
        var gate = TerminalFrameGate(previous: old, blankTimeout: 0.65)
        XCTAssertEqual(gate.inspect(nil, elapsed: 1), .wait)
        XCTAssertEqual(gate.inspect(empty, elapsed: 1.1), .wait)
        XCTAssertEqual(gate.inspect(empty, elapsed: 1.8), .blank)
        var remote = TerminalFrameGate(previous: old, blankTimeout: 30)
        XCTAssertEqual(remote.inspect(empty, elapsed: 1.1), .wait)
    }
}
