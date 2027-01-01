import XCTest
@testable import SpaceManager

final class ParkHiddenPanesTests: XCTestCase {
    func testOnlyHiddenAttachedPanesPastTheGraceArePutDown() {
        let now = Date(timeIntervalSince1970: 10_000)
        let attached: Set<String> = ["ws@mac/a", "ws@mac/b", "ws@mac/c", "ws@mac/d"]
        let lastDisplayed: [String: Date] = [
            "ws@mac/b": now.addingTimeInterval(-60),        // 1분 전에 봄: 아직 둔다
            "ws@mac/c": now.addingTimeInterval(-11 * 60),   // 11분 전: 내린다
        ]
        let park = LayoutTerminals.toPark(attached: attached, displayed: ["ws@mac/a"], lastDisplayed: lastDisplayed,
                                          now: now, grace: LayoutTerminals.parkAfter)
        // a는 지금 보이고, b는 방금 봤고, c는 오래됐고, d는 이번 실행에서 한 번도 보이지 않았다(앱이 막 떴다 등).
        XCTAssertEqual(park, ["ws@mac/c", "ws@mac/d"])
    }

    /// 다시 붙은 패널을 1분 타이머 사이에 떠나도, 떠난 순간이 마지막으로 보인 때다(SEOL 11/09: 1분도 안 돼 돌아와도
    /// 다시 붙었다).
    func testLeavingBetweenTimerTicksCountsAsSeenThen() {
        let terminals = LayoutTerminals()
        let start = Date(timeIntervalSince1970: 10_000)
        terminals.note(displayed: ["ws@mac/a"], now: start)
        terminals.note(displayed: ["ws@mac/b"], now: start.addingTimeInterval(20))   // 탭을 바꿨다
        XCTAssertEqual(terminals.lastSeen("ws@mac/a"), start.addingTimeInterval(20))
        XCTAssertEqual(terminals.lastSeen("ws@mac/b"), start.addingTimeInterval(20))
        terminals.note(displayed: [], now: start.addingTimeInterval(50))              // 창이 가려졌다
        XCTAssertEqual(terminals.lastSeen("ws@mac/a"), start.addingTimeInterval(20))
        XCTAssertEqual(terminals.lastSeen("ws@mac/b"), start.addingTimeInterval(50))
    }

    func testOnlyRecentHealthyConnectionsGetExtraTime() {
        let now = Date()
        let ages = ["ws@mac/current": 54, "ws@mac/old": 56, "away@mac/recent": 29,
                    "away@mac/old": 31, "ws@mac/dropped": 11]
        let seen = ages.mapValues { now.addingTimeInterval(-60 * Double($0)) }
        let attached = Set(ages.keys)
        let healthy = attached.subtracting(["ws@mac/dropped"])
        XCTAssertEqual(LayoutTerminals.toPark(attached: attached, displayed: ["ws@mac/visible"],
            lastDisplayed: seen, now: now, grace: 600, healthy: healthy),
            ["away@mac/old", "ws@mac/dropped", "ws@mac/old"])
        let many = Dictionary(uniqueKeysWithValues: (0...LayoutTerminals.recentLimit).map {
            ("ws@mac/\($0)", now.addingTimeInterval(-700 - Double($0)))
        })
        XCTAssertEqual(LayoutTerminals.toPark(attached: Set(many.keys), displayed: [], lastDisplayed: many,
            now: now, grace: 600, healthy: Set(many.keys)), ["ws@mac/\(LayoutTerminals.recentLimit)"])
    }

    func testNothingAttachedNothingToPutDown() {
        XCTAssertEqual(LayoutTerminals.toPark(attached: [], displayed: [], lastDisplayed: [:], now: Date(), grace: 600), [])
    }
}
