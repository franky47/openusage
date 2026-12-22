import XCTest
@testable import OpenUsage

func utc(_ value: String, file: StaticString = #filePath, line: UInt = #line) -> Date {
    guard let date = OpenUsageISO8601.date(from: value) else {
        XCTFail("Bad test date \(value)", file: file, line: line)
        return .distantPast
    }
    return date
}

func assertLine(
    _ plan: PacePlanner.LimitPlan, _ expected: [(time: String, value: Double)],
    file: StaticString = #filePath, line: UInt = #line
) {
    let points = plan.line.points
    XCTAssertEqual(points.map(\.time), expected.map { utc($0.time) }, file: file, line: line)
    for (point, corner) in zip(points, expected) {
        XCTAssertEqual(point.value, corner.value, accuracy: 0.001, "at \(corner.time)", file: file, line: line)
    }
}

enum PacePlannerFixture {
    static let week: TimeInterval = 7 * 24 * 60 * 60
    static let windowStart = "2026-12-22T04:00:00Z"

    static var paris: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    static func weekly(_ expiry: String, id: String = "weekly#1") -> PacePlanner.ResetItem {
        .init(id: id, expiresAt: utc(expiry), kind: .weekly)
    }

    static func fableOnly(_ expiry: String, id: String = "fable#1") -> PacePlanner.ResetItem {
        .init(id: id, expiresAt: utc(expiry), kind: .fableOnly)
    }

    static func credit(_ expiry: String, id: String = "credit") -> PacePlanner.ResetItem {
        .init(id: id, expiresAt: utc(expiry), kind: .codexCredit)
    }

    static func limit(resetsAt: String, used: Double = 0) -> PacePlanner.Limit {
        .init(window: .init(resetsAt: utc(resetsAt), period: week), used: used, anchors: [])
    }

    static func claudeInput(
        now: String, resetsAt: String = "2026-12-29T04:00:00Z", used: Double = 0,
        resets: [PacePlanner.ResetItem] = []
    ) -> PacePlanner.Input {
        let limit = limit(resetsAt: resetsAt, used: used)
        return .init(limits: [.weekly: limit, .fable: limit], resets: resets, usedResets: [],
                     now: utc(now), calendar: paris)
    }

    static func claude(
        now: String, resetsAt: String = "2026-12-29T04:00:00Z", resets: [PacePlanner.ResetItem]
    ) -> [PacePlanner.LimitID: PacePlanner.LimitPlan] {
        PacePlanner.plan(claudeInput(now: now, resetsAt: resetsAt, resets: resets))
    }

    static func codexInput(
        now: String, resetsAt: String = "2026-12-27T13:49:28Z", resets: [PacePlanner.ResetItem]
    ) -> PacePlanner.Input {
        .init(limits: [.weekly: limit(resetsAt: resetsAt)], resets: resets, usedResets: [],
              now: utc(now), calendar: paris)
    }

    static func applyingMovedAnchors(
        from previous: PacePlanner.Input, to current: PacePlanner.Input
    ) -> PacePlanner.Input {
        var result = current
        for (id, moved) in PacePlanner.movedAnchors(from: previous, to: current) {
            result.limits[id]?.anchors += moved
        }
        return result
    }
}
