import XCTest
@testable import OpenUsage

/// The plan's own cases (V1 to V14), named after their row in the table.
final class PacePlannerTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    func testV1TargetComesFromTheExpiry() throws {
        let plan = Fixture.claude(now: "2026-12-24T04:00:00Z", resets: [Fixture.weekly("2026-12-25T07:59:00Z")])

        for limit in [PacePlanner.LimitID.weekly, .fable] {
            let result = try XCTUnwrap(plan[limit])
            XCTAssertEqual(result.plannedReset, .init(itemID: "weekly#1", target: utc("2026-12-25T07:29:00Z")))
            XCTAssertEqual(result.pace, 63.59, accuracy: 0.005)
            XCTAssertEqual(result.plain, 28.57, accuracy: 0.005)
            assertLine(result, [
                ("2026-12-22T04:00:00Z", 0),
                ("2026-12-25T07:29:00Z", 100), ("2026-12-25T07:29:00Z", 0),
                ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
                ("2027-01-05T04:00:00Z", 100)
            ])
        }
    }

    func testV2LateExpiryTargetsTheHalfwayPoint() throws {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-28T21:00:00Z")])

        XCTAssertEqual(plan[.weekly]?.plannedReset?.target, utc("2026-12-25T16:00:00Z"))
        XCTAssertEqual(plan[.fable]?.plannedReset?.target, utc("2026-12-25T16:00:00Z"))
    }

    func testV3CodexCreditStartsANewWindow() throws {
        let plan = PacePlanner.plan(Fixture.codexInput(
            now: "2026-12-21T20:21:25Z", resets: [Fixture.credit("2026-12-26T06:14:08Z")]
        ))
        let weekly = try XCTUnwrap(plan[.weekly])

        XCTAssertEqual(weekly.plannedReset?.target, utc("2026-12-25T21:00:00Z"))
        XCTAssertEqual(weekly.pace, 24.01, accuracy: 0.005)
        assertLine(weekly, [
            ("2026-12-20T13:49:28Z", 0),
            ("2026-12-25T21:00:00Z", 100), ("2026-12-25T21:00:00Z", 0),
            ("2027-01-01T21:00:00Z", 100)
        ])
    }

    func testV4FableOnlyResetGivesTheWeeklyWindow150Points() throws {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.fableOnly("2026-12-28T21:00:00Z")])

        assertLine(try XCTUnwrap(plan[.fable]), [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-25T16:00:00Z", 100), ("2026-12-25T16:00:00Z", 0),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])
        assertLine(try XCTUnwrap(plan[.weekly]), [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-25T16:00:00Z", 75), ("2026-12-25T16:00:00Z", 25),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])
    }

    func testV5EarlyFableOnlyTargetRaisesTheWeeklyLineTo50() throws {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.fableOnly("2026-12-23T14:06:00Z")])

        assertLine(try XCTUnwrap(plan[.weekly]), [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-23T13:36:00Z", 50), ("2026-12-23T13:36:00Z", 0),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])
    }

    func testV6ResetThatExpiresEarlyInTheNextWindowGoesIntoThisOne() {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-29T13:00:00Z")])

        XCTAssertEqual(plan[.weekly]?.plannedReset?.target, utc("2026-12-25T16:00:00Z"))
        XCTAssertNil(plan[.weekly]?.nextPlannedReset)
    }

    func testV7TwoResetsSpreadOverTheTwoWindowsBeforeTheirExpiry() {
        let resets = [Fixture.fableOnly("2027-03-09T07:59:00Z", id: "march#1"),
                      Fixture.fableOnly("2027-03-09T07:59:00Z", id: "march#2")]

        let inFebruary = Fixture.claude(
            now: "2027-02-20T12:00:00Z", resetsAt: "2027-02-23T04:00:00Z", resets: resets
        )
        XCTAssertNil(inFebruary[.fable]?.plannedReset)
        XCTAssertEqual(inFebruary[.fable]?.nextPlannedReset,
                       .init(itemID: "march#1", target: utc("2027-02-26T16:00:00Z")))

        let oneWindowLater = Fixture.claude(
            now: "2027-02-23T12:00:00Z", resetsAt: "2027-03-02T04:00:00Z", resets: resets
        )
        XCTAssertEqual(oneWindowLater[.fable]?.plannedReset?.itemID, "march#1")
        XCTAssertEqual(oneWindowLater[.fable]?.nextPlannedReset,
                       .init(itemID: "march#2", target: utc("2027-03-05T16:00:00Z")))
    }

    func testV8UsingTheResetEarlyRestartsTheLineAndTakesTheWindow() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-24T09:55:00Z", used: 100, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        var after = Fixture.claudeInput(
            now: "2026-12-24T10:00:00Z", used: 0, resets: [Fixture.weekly("2026-12-28T21:00:00Z", id: "other#1")]
        )
        after.usedResets = [.init(usedAt: utc("2026-12-24T10:00:00Z"), kind: .weekly)]
        after = Fixture.applyingMovedAnchors(from: before, to: after)

        XCTAssertEqual(after.limits[.weekly]?.anchors.last,
                       .init(time: utc("2026-12-24T10:00:00Z"), value: 0, used: 0))
        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertNil(weekly.plannedReset)
        XCTAssertEqual(weekly.pace, 0)
        assertLine(weekly, [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-24T10:00:00Z", 71.539), ("2026-12-24T10:00:00Z", 0),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])
    }

    func testV9MissedTargetHoldsUntilTheExpiryThenFollowsThePlainLine() throws {
        let resets = [Fixture.weekly("2026-12-25T07:59:00Z")]

        let holding = try XCTUnwrap(Fixture.claude(now: "2026-12-25T07:40:00Z", resets: resets)[.weekly])
        XCTAssertEqual(holding.pace, 100)
        XCTAssertEqual(holding.plannedReset?.itemID, "weekly#1")
        assertLine(holding, [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-25T07:29:00Z", 100), ("2026-12-25T07:59:00Z", 100),
            ("2026-12-25T07:59:00Z", 45.228),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])

        let expired = try XCTUnwrap(Fixture.claude(now: "2026-12-25T08:00:00Z", resets: resets)[.weekly])
        XCTAssertEqual(expired.pace, expired.plain, accuracy: 0.001)
        XCTAssertNil(expired.plannedReset)
    }

    func testV10AwakeHoursFollowLocalTimeAcrossTheDSTChange() {
        let targets = [
            ("2027-03-27T06:45:00Z", "2027-03-26T21:00:00Z"),
            ("2027-03-27T07:45:00Z", "2027-03-27T07:15:00Z"),
            ("2027-03-28T05:00:00Z", "2027-03-27T21:00:00Z"),
            ("2027-03-28T06:45:00Z", "2027-03-28T06:15:00Z"),
            ("2027-03-28T21:30:00Z", "2027-03-28T20:00:00Z"),
            ("2027-03-29T05:00:00Z", "2027-03-28T20:00:00Z")
        ]
        for (expiry, target) in targets {
            let plan = Fixture.claude(
                now: "2027-03-26T04:00:00Z", resetsAt: "2027-04-02T04:00:00Z", resets: [Fixture.weekly(expiry)]
            )
            XCTAssertEqual(plan[.weekly]?.plannedReset?.target, utc(target), "expiry \(expiry)")
        }
    }

    func testV11CodexCreditThatExpiresInTheNextWindowStaysThere() throws {
        let plan = PacePlanner.plan(Fixture.codexInput(
            now: "2026-12-21T20:21:25Z", resets: [Fixture.credit("2026-12-30T12:00:00Z")]
        ))
        let weekly = try XCTUnwrap(plan[.weekly])

        XCTAssertNil(weekly.plannedReset)
        XCTAssertEqual(weekly.pace, weekly.plain, accuracy: 0.001)
        XCTAssertEqual(weekly.nextPlannedReset?.target, utc("2026-12-30T11:30:00Z"))
        assertLine(weekly, [
            ("2026-12-20T13:49:28Z", 0),
            ("2026-12-27T13:49:28Z", 100), ("2026-12-27T13:49:28Z", 0),
            ("2026-12-30T11:30:00Z", 100)
        ])
    }

    func testV12TwoCodexCreditsEachGoIntoTheWindowTheyExpireIn() throws {
        let plan = PacePlanner.plan(Fixture.codexInput(now: "2026-12-21T20:21:25Z", resets: [
            Fixture.credit("2026-12-26T06:14:08Z", id: "first"), Fixture.credit("2026-12-30T12:00:00Z", id: "second")
        ]))
        let weekly = try XCTUnwrap(plan[.weekly])

        XCTAssertEqual(weekly.plannedReset, .init(itemID: "first", target: utc("2026-12-25T21:00:00Z")))
        XCTAssertEqual(weekly.nextPlannedReset, .init(itemID: "second", target: utc("2026-12-30T11:30:00Z")))
    }

    func testV13TwoClaudeResetsTakeThisWindowAndTheNext() {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [
            Fixture.weekly("2026-12-27T12:00:00Z", id: "first"), Fixture.weekly("2026-12-29T13:00:00Z", id: "second")
        ])

        for limit in [PacePlanner.LimitID.weekly, .fable] {
            XCTAssertEqual(plan[limit]?.plannedReset, .init(itemID: "first", target: utc("2026-12-25T16:00:00Z")))
            XCTAssertEqual(plan[limit]?.nextPlannedReset, .init(itemID: "second", target: utc("2026-12-29T12:30:00Z")))
        }
    }

    func testV14CodexCreditStartsTheWindowThatTheNextCreditGoesInto() {
        let resets = [Fixture.credit("2026-12-30T12:00:00Z", id: "first"),
                      Fixture.credit("2026-12-31T12:00:00Z", id: "second")]
        let first = PacePlanner.PlannedReset(itemID: "first", target: utc("2026-12-30T11:30:00Z"))

        let plan = PacePlanner.plan(Fixture.codexInput(now: "2026-12-21T20:21:25Z", resets: resets))
        XCTAssertNil(plan[.weekly]?.plannedReset)
        XCTAssertEqual(plan[.weekly]?.nextPlannedReset, first)

        let oneWindowLater = PacePlanner.plan(Fixture.codexInput(
            now: "2026-12-27T14:00:00Z", resetsAt: "2027-01-03T13:49:28Z", resets: resets
        ))
        XCTAssertEqual(oneWindowLater[.weekly]?.plannedReset, first)
        XCTAssertEqual(oneWindowLater[.weekly]?.nextPlannedReset,
                       .init(itemID: "second", target: utc("2026-12-31T11:30:00Z")))
    }
}
