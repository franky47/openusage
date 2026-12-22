import XCTest
@testable import OpenUsage

/// The row, tick and alerts of a limit whose pace line differs from the plain line.
final class PlannedPaceTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    /// Halfway through the climb to the target on 25 Dec 16:00.
    private let halfway = "2026-12-23T22:00:00Z"
    private let lateWeekly = Fixture.weekly("2026-12-28T21:00:00Z")

    private func data(
        used: Double, resets: [PacePlanner.ResetItem], limit: PacePlanner.LimitID = .weekly,
        anchors: [PacePlanner.Anchor] = [], alwaysShowPacing: Bool = false,
        plannedResetsAt: String = "2026-12-29T04:00:00Z"
    ) throws -> WidgetData {
        var input = Fixture.claudeInput(now: Fixture.windowStart, resetsAt: plannedResetsAt, resets: resets)
        input.limits[limit]?.anchors = anchors
        var data = WidgetData(
            title: "Weekly", icon: .providerMark("claude"), kind: .percent, used: used, limit: 100
        )
        data.resetsAt = utc("2026-12-29T04:00:00Z")
        data.periodDurationMs = MetricPeriod.weekMs
        data.alwaysShowPacing = alwaysShowPacing
        data.plannedPace = try XCTUnwrap(PlannedPace(input: input, resource: limit.rawValue, data: data))
        return data
    }

    /// The weekly reset of V8, used at 100% on 24 Dec 10:00.
    private func afterAUsedReset(
        used: Double, alwaysShowPacing: Bool = false, plannedResetsAt: String = "2026-12-29T04:00:00Z"
    ) throws -> WidgetData {
        let use = utc("2026-12-24T10:00:00Z")
        return try data(
            used: used, resets: [],
            anchors: [.init(time: use, value: 77, used: 100), .init(time: use, value: 0, used: 0)],
            alwaysShowPacing: alwaysShowPacing, plannedResetsAt: plannedResetsAt
        )
    }

    /// Halfway from the use to the window end.
    private let halfwayAfterUse = "2026-12-26T19:00:00Z"

    private func note(_ data: WidgetData, at now: String) -> String? {
        data.projectionNote(for: data.meterState(now: utc(now)), now: utc(now))
    }

    func testTheProjectionStopsAtTheTarget() throws {
        let healthy = try data(used: 37.5, resets: [lateWeekly])
        XCTAssertEqual(healthy.meterState(now: utc(halfway)), .healthy(projectedFraction: 0.75))
        XCTAssertEqual(note(healthy, at: halfway), "~25% left at target")

        let close = try data(used: 48, resets: [lateWeekly])
        XCTAssertEqual(
            close.meterState(now: utc(halfway)), .closeToLimit(spare: "~4% spare", projectedFraction: 0.96)
        )
        XCTAssertEqual(note(close, at: halfway), "~96% used at target")

        let exact = try data(used: 50, resets: [lateWeekly])
        XCTAssertEqual(exact.meterState(now: utc(halfway)), .runningOut(eta: nil, projectedFraction: 1))
        XCTAssertEqual(note(exact, at: halfway), "~100% used at target")
    }

    func testTheAlertsFollowThePlan() throws {
        let planned = try data(used: 37.5, resets: [lateWeekly])
        var plain = planned
        plain.plannedPace = nil

        XCTAssertEqual(PaceNotificationLogic.bucket(for: planned.meterState(now: utc(halfway))), .healthy)
        XCTAssertEqual(PaceNotificationLogic.bucket(for: plain.meterState(now: utc(halfway))), .runningOut)
    }

    func testTheRunOutTimeUsesTheRateSinceTheAnchor() throws {
        let data = try data(used: 60, resets: [lateWeekly])

        guard case .runningOut(let eta, let projected) = data.meterState(now: utc(halfway)) else {
            return XCTFail("expected runningOut")
        }
        XCTAssertEqual(eta, "Limit in 1d 4h")
        XCTAssertEqual(projected, 1.2, accuracy: 0.001)
        XCTAssertEqual(note(data, at: halfway), "~20% over limit at target")
    }

    func testTheRateStartsAtTheAnchor() throws {
        let anchor = PacePlanner.Anchor(time: utc("2026-12-23T04:00:00Z"), value: 14, used: 40)
        let data = try data(used: 50, resets: [Fixture.weekly("2026-12-25T07:59:00Z")], anchors: [anchor])

        guard case .healthy(let projected) = data.meterState(now: utc("2026-12-24T04:00:00Z")) else {
            return XCTFail("expected healthy")
        }
        XCTAssertEqual(projected, 0.50 + 0.10 * (27 + 29.0 / 60) / 24, accuracy: 0.001)
    }

    func testTheTickSitsAtThePaceValueInBothDisplayModes() throws {
        var data = try data(used: 37.5, resets: [lateWeekly])
        let state = data.meterState(now: utc(halfway))
        XCTAssertNil(data.paceTick(for: state, now: utc(halfway)))

        data.alwaysShowPacing = true
        XCTAssertEqual(try XCTUnwrap(data.paceTick(for: state, now: utc(halfway))), 0.5, accuracy: 0.001)
        data.displayMode = .remaining
        data.plannedPace = PlannedPace(
            input: Fixture.claudeInput(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]),
            resource: "weekly", data: data
        )
        let morning = utc("2026-12-24T04:00:00Z")
        XCTAssertEqual(try XCTUnwrap(data.paceTick(for: state, now: morning)), 1 - 0.6359, accuracy: 0.0001)
    }

    func testTheWeeklyVerdictBeforeAFableDropComparesWithTheLineAtTheTarget() throws {
        let fable = Fixture.fableOnly("2026-12-28T21:00:00Z")
        let healthy = try data(used: 25, resets: [fable])
        XCTAssertEqual(healthy.meterState(now: utc(halfway)), .healthy(projectedFraction: 0.5))
        XCTAssertEqual(note(healthy, at: halfway), "~25% left at target")

        let close = try data(used: 36, resets: [fable])
        XCTAssertEqual(
            close.meterState(now: utc(halfway)), .closeToLimit(spare: "~3% spare", projectedFraction: 0.72)
        )

        let over = try data(used: 40, resets: [fable])
        XCTAssertEqual(over.meterState(now: utc(halfway)), .runningOut(eta: nil, projectedFraction: 0.8))
        XCTAssertEqual(note(over, at: halfway), "~5% over pace at target")
    }

    func testAMissedTargetHasLevelColorsAndNoTick() throws {
        let data = try data(used: 85, resets: [Fixture.weekly("2026-12-25T07:59:00Z")], alwaysShowPacing: true)
        let missed = utc("2026-12-25T07:40:00Z")

        XCTAssertEqual(data.meterState(now: missed), .level(.warning))
        XCTAssertNil(data.paceTick(for: data.meterState(now: missed), now: missed))
        XCTAssertNil(note(data, at: "2026-12-25T07:40:00Z"))
    }

    func testTheSafeguardsOfThePlainPaceStillApply() throws {
        let young = "2026-12-22T05:00:00Z"
        XCTAssertEqual(try data(used: 20, resets: [lateWeekly]).meterState(now: utc(young)), .level(.normal))
        let early = "2026-12-22T06:00:00Z"
        XCTAssertEqual(try data(used: 4, resets: [lateWeekly]).meterState(now: utc(early)), .level(.normal))
        XCTAssertEqual(try data(used: 0, resets: [lateWeekly]).meterState(now: utc(halfway)), .level(.normal))
        XCTAssertEqual(try data(used: 100, resets: [lateWeekly]).meterState(now: utc(halfway)), .spent)
    }

    func testWithoutAPlannedResetTheRowPacesAgainstTheReset() throws {
        let unplanned = try data(used: 20, resets: [], alwaysShowPacing: true)
        var plain = unplanned
        plain.plannedPace = nil
        let now = utc(halfway)

        XCTAssertEqual(unplanned.meterState(now: now), plain.meterState(now: now))
        XCTAssertEqual(
            unplanned.paceTick(for: unplanned.meterState(now: now), now: now),
            plain.paceTick(for: plain.meterState(now: now), now: now)
        )
        XCTAssertEqual(note(unplanned, at: halfway), plain.meterState(now: now).tooltip)
    }

    func testAfterAUsedResetTheRowPacesFromTheUseToTheWindowEnd() throws {
        let over = try afterAUsedReset(used: 60)
        guard case .runningOut(let eta, let projected) = over.meterState(now: utc(halfwayAfterUse)) else {
            return XCTFail("expected runningOut")
        }
        XCTAssertEqual(eta, "Limit in 1d 14h")
        XCTAssertEqual(projected, 1.2, accuracy: 0.001)
        XCTAssertEqual(note(over, at: halfwayAfterUse), "~20% over limit at reset")

        let healthy = try afterAUsedReset(used: 40)
        guard case .healthy(let landing) = healthy.meterState(now: utc(halfwayAfterUse)) else {
            return XCTFail("expected healthy")
        }
        XCTAssertEqual(landing, 0.8, accuracy: 0.001)
        XCTAssertEqual(note(healthy, at: halfwayAfterUse), "~20% left at reset")
    }

    func testAfterAUsedResetTheTickAndAlertsFollowThePlan() throws {
        let row = try afterAUsedReset(used: 60)
        var plain = row
        plain.plannedPace = nil
        let now = utc(halfwayAfterUse)

        XCTAssertEqual(try XCTUnwrap(row.paceTick(for: row.meterState(now: now), now: now)), 0.5, accuracy: 0.001)
        XCTAssertEqual(PaceNotificationLogic.bucket(for: row.meterState(now: now)), .runningOut)
        XCTAssertEqual(PaceNotificationLogic.bucket(for: plain.meterState(now: now)), .close)
    }

    func testAfterAUsedResetTheSafeguardsStartAgain() throws {
        let tooSoon = utc("2026-12-24T11:00:00Z")
        let row = try afterAUsedReset(used: 20, alwaysShowPacing: true)
        XCTAssertEqual(row.meterState(now: tooSoon), .level(.normal))
        XCTAssertNil(row.paceTick(for: row.meterState(now: tooSoon), now: tooSoon))

        let early = utc("2026-12-24T12:00:00Z")
        XCTAssertEqual(try afterAUsedReset(used: 4).meterState(now: early), .level(.normal))
    }

    func testAMovedAnchorWithoutAPlannedResetSetsTheRate() throws {
        let anchor = PacePlanner.Anchor(time: utc("2026-12-25T16:00:00Z"), value: 90, used: 40)
        let row = try data(used: 60, resets: [], anchors: [anchor], alwaysShowPacing: true)
        let now = utc("2026-12-27T10:00:00Z")
        let state = row.meterState(now: now)

        guard case .healthy(let projected) = state else { return XCTFail("expected healthy") }
        XCTAssertEqual(projected, 0.8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(row.paceTick(for: state, now: now)), 0.95, accuracy: 0.001)
    }

    func testAOneSecondResetTimeChangeKeepsTheRow() throws {
        let shifted = "2026-12-29T03:59:59Z"
        let now = utc(halfwayAfterUse)
        guard case .healthy(let projected) = try afterAUsedReset(used: 40, plannedResetsAt: shifted)
            .meterState(now: now) else { return XCTFail("expected healthy") }
        XCTAssertEqual(projected, 0.8, accuracy: 0.001)

        let unplanned = try data(used: 20, resets: [], plannedResetsAt: shifted)
        var plain = unplanned
        plain.plannedPace = nil
        XCTAssertEqual(unplanned.meterState(now: now), plain.meterState(now: now))
    }

    func testAPlanForAnotherWindowIsIgnored() throws {
        let input = Fixture.claudeInput(now: Fixture.windowStart, resets: [lateWeekly])
        var data = try data(used: 20, resets: [lateWeekly])

        XCTAssertNil(PlannedPace(input: input, resource: "session", data: data))
        data.resetsAt = utc("2027-01-05T04:00:00Z")
        XCTAssertNil(PlannedPace(input: input, resource: "weekly", data: data))
    }
}
