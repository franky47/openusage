import XCTest
@testable import OpenUsage

/// Rule details that the V1 to V14 table does not reach.
final class PacePlannerRulesTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    // MARK: - R1, R2: which resets count, and when

    func testNoResetMeansThePlainLine() throws {
        let weekly = try XCTUnwrap(Fixture.claude(now: "2026-12-24T04:00:00Z", resets: [])[.weekly])

        XCTAssertNil(weekly.plannedReset)
        XCTAssertEqual(weekly.pace, weekly.plain, accuracy: 0.001)
        XCTAssertEqual(weekly.anchor, .init(time: utc(Fixture.windowStart), value: 0, used: 0))
    }

    func testFableOnlyResetNeedsAFableLimit() {
        var input = Fixture.claudeInput(now: Fixture.windowStart, resets: [Fixture.fableOnly("2026-12-28T21:00:00Z")])
        input.limits[.fable] = nil

        XCTAssertNil(PacePlanner.plan(input)[.weekly]?.plannedReset)
    }

    func testNoAwakeInstantAfterTheWindowStartMeansNoPlan() {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-22T07:15:00Z")])

        XCTAssertNil(plan[.weekly]?.plannedReset)
    }

    func testAwakeHoursIncludeBothEnds() {
        for (expiry, target) in [("2026-12-23T07:30:00Z", "2026-12-23T07:00:00Z"),
                                 ("2026-12-23T21:30:00Z", "2026-12-23T21:00:00Z")] {
            let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.weekly(expiry)])
            XCTAssertEqual(plan[.weekly]?.plannedReset?.target, utc(target))
        }
    }

    // MARK: - R4: anchors

    func testResetThatAppearsMovesTheAnchorAndKeepsThePast() throws {
        let before = Fixture.claudeInput(now: "2026-12-24T03:30:00Z", used: 20)
        let appeared = Fixture.claudeInput(
            now: "2026-12-24T04:00:00Z", used: 20, resets: [Fixture.weekly("2026-12-28T21:00:00Z")]
        )
        let after = Fixture.applyingMovedAnchors(from: before, to: appeared)

        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.anchor.time, utc("2026-12-24T04:00:00Z"))
        XCTAssertEqual(weekly.anchor.value, 28.571, accuracy: 0.001)
        XCTAssertEqual(weekly.anchor.used, 20)
        XCTAssertEqual(weekly.pace, 28.571, accuracy: 0.001)
        XCTAssertEqual(weekly.line.value(at: utc("2026-12-23T04:00:00Z")), 14.286, accuracy: 0.001)
        XCTAssertEqual(weekly.plannedReset?.target, utc("2026-12-25T21:00:00Z"))
        XCTAssertTrue(PacePlanner.movedAnchors(from: after, to: after).isEmpty)
    }

    func testResetThatGoesAwayKeepsThePaceValueAndRisesToTheWindowEnd() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-24T03:30:00Z", resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        let after = Fixture.applyingMovedAnchors(from: before, to: Fixture.claudeInput(now: "2026-12-24T04:00:00Z"))

        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.pace, 63.59, accuracy: 0.005)
        XCTAssertEqual(weekly.line.value(at: utc("2026-12-26T16:00:00Z")), 81.795, accuracy: 0.005)
    }

    func testExpiredResetMovesTheAnchorOntoThePlainLine() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-25T07:40:00Z", resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        let after = Fixture.applyingMovedAnchors(from: before, to: Fixture.claudeInput(now: "2026-12-25T08:10:00Z"))

        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.anchor.time, utc("2026-12-25T08:10:00Z"))
        XCTAssertEqual(weekly.pace, weekly.plain, accuracy: 0.001)
    }

    func testAMissedTargetKeepsItsPartOfTheLineAfterTheResetExpires() throws {
        for lastReading in ["2026-12-25T06:00:00Z", "2026-12-25T07:40:00Z"] {
            let before = Fixture.claudeInput(
                now: lastReading, used: 80, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
            )
            let after = Fixture.applyingMovedAnchors(
                from: before, to: Fixture.claudeInput(now: "2026-12-25T08:05:00Z", used: 90)
            )

            let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
            assertLine(weekly, [
                ("2026-12-22T04:00:00Z", 0),
                ("2026-12-25T07:29:00Z", 100), ("2026-12-25T07:59:00Z", 100),
                ("2026-12-25T07:59:00Z", 45.228), ("2026-12-25T08:05:00Z", 45.288),
                ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
                ("2027-01-05T04:00:00Z", 100)
            ])
            XCTAssertEqual(weekly.anchor.used, 90)
            XCTAssertTrue(PacePlanner.movedAnchors(from: after, to: after).isEmpty)
        }
    }

    func testAnExpiredResetDoesNotTakeAWindow() {
        let plan = Fixture.claude(now: "2026-12-24T04:00:00Z", resets: [
            Fixture.weekly("2026-12-23T12:00:00Z", id: "first"), Fixture.weekly("2026-12-27T12:00:00Z", id: "second")
        ])

        XCTAssertEqual(plan[.weekly]?.plannedReset, .init(itemID: "second", target: utc("2026-12-25T16:00:00Z")))
    }

    func testAResetThatExpiresKeepsItsPastWhenTheNextOneIsPlanned() throws {
        let resets = [Fixture.weekly("2026-12-23T12:00:00Z", id: "first"),
                      Fixture.weekly("2026-12-27T12:00:00Z", id: "second")]
        let before = Fixture.claudeInput(now: "2026-12-23T11:00:00Z", resets: resets)
        let after = Fixture.applyingMovedAnchors(
            from: before, to: Fixture.claudeInput(now: "2026-12-23T12:05:00Z", resets: resets)
        )

        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.pace, weekly.plain, accuracy: 0.001)
        XCTAssertEqual(weekly.plannedReset, .init(itemID: "second", target: utc("2026-12-25T21:00:00Z")))
        XCTAssertEqual(weekly.line.value(at: utc("2026-12-23T11:30:00Z")), 100)
        XCTAssertEqual(weekly.line.value(at: utc("2026-12-23T11:59:00Z")), 100)
        XCTAssertTrue(PacePlanner.movedAnchors(from: after, to: after).isEmpty)
    }

    /// Only a refresh writes the anchor that the next plan starts from.
    func testAResetThatExpiresBetweenRefreshesDoesNotStartTheNextPlan() throws {
        let input = Fixture.claudeInput(now: "2026-12-23T11:00:00Z", resets: [
            Fixture.weekly("2026-12-23T12:00:00Z", id: "first"), Fixture.weekly("2026-12-27T12:00:00Z", id: "second")
        ])
        let window = try XCTUnwrap(input.limits[.weekly]).window
        let weekly = try XCTUnwrap(input.plan(for: "weekly", window: window, at: utc("2026-12-23T12:05:00Z")))

        XCTAssertNil(weekly.plannedReset)
        XCTAssertEqual(weekly.pace, weekly.plain, accuracy: 0.001)
    }

    func testAResetUsedAfterItsTargetKeepsTheHoldInTheLine() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-25T07:20:00Z", used: 90, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        var after = Fixture.claudeInput(now: "2026-12-25T07:50:00Z", used: 1)
        after.usedResets = [.init(usedAt: utc("2026-12-25T07:45:00Z"), kind: .weekly)]
        after = Fixture.applyingMovedAnchors(from: before, to: after)

        assertLine(try XCTUnwrap(PacePlanner.plan(after)[.weekly]), [
            ("2026-12-22T04:00:00Z", 0),
            ("2026-12-25T07:29:00Z", 100), ("2026-12-25T07:45:00Z", 100), ("2026-12-25T07:45:00Z", 0),
            ("2026-12-29T04:00:00Z", 100), ("2026-12-29T04:00:00Z", 0),
            ("2027-01-05T04:00:00Z", 100)
        ])
    }

    func testAMovedExpiryKeepsThePaceValue() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-24T03:55:00Z", used: 20, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        let after = Fixture.applyingMovedAnchors(from: before, to: Fixture.claudeInput(
            now: "2026-12-24T04:00:00Z", used: 21, resets: [Fixture.weekly("2026-12-28T07:59:00Z")]
        ))

        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.pace, 63.59, accuracy: 0.005)
        XCTAssertEqual(weekly.anchor.time, utc("2026-12-24T04:00:00Z"))
        XCTAssertEqual(weekly.anchor.used, 21)
        XCTAssertTrue(PacePlanner.movedAnchors(from: after, to: after).isEmpty)
    }

    func testAOneSecondResetTimeChangeDoesNotMoveTheTarget() {
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let inputs = ["2026-12-29T04:00:00Z", "2026-12-29T03:59:59Z"].map { resetsAt in
            var input = Fixture.claudeInput(
                now: "2026-12-24T04:00:00Z", resetsAt: resetsAt, resets: [Fixture.weekly("2026-12-28T21:00:00Z")]
            )
            input.calendar = pacific
            return input
        }

        XCTAssertTrue(PacePlanner.movedAnchors(from: inputs[0], to: inputs[1]).isEmpty)
        XCTAssertTrue(PacePlanner.movedAnchors(from: inputs[1], to: inputs[0]).isEmpty)
    }

    func testAReadingLongAfterAResetCountsAllItsUsage() {
        let before = Fixture.claudeInput(now: "2026-12-24T03:55:00Z", used: 90)
        for (kind, weekly) in [(PacePlanner.ResetKind.weekly, PacePlanner.Anchor(time: utc("2026-12-24T04:00:00Z"), value: 0, used: 0)),
                               (.fableOnly, .init(time: utc("2026-12-24T04:00:00Z"), value: 45, used: 45))] {
            var after = Fixture.claudeInput(now: "2026-12-25T04:00:00Z", used: 45)
            after.usedResets = [.init(usedAt: utc("2026-12-24T04:00:00Z"), kind: kind)]
            let moved = PacePlanner.movedAnchors(from: before, to: after)

            XCTAssertEqual(moved[.weekly]?.last, weekly)
            XCTAssertEqual(moved[.fable]?.last, .init(time: utc("2026-12-24T04:00:00Z"), value: 0, used: 0))
        }
    }

    func testAResetFoundFromTheMeterKeepsTheMeasuredUsage() {
        let before = Fixture.claudeInput(now: "2026-12-24T03:55:00Z", used: 90)
        var after = Fixture.claudeInput(now: "2026-12-24T04:00:00Z", used: 3)
        after.usedResets = [.init(usedAt: after.now, kind: .weekly)]

        XCTAssertEqual(PacePlanner.movedAnchors(from: before, to: after)[.weekly]?.last?.used, 3)
    }

    func testUnchangedPlanKeepsTheAnchors() {
        let resets = [Fixture.weekly("2026-12-25T07:59:00Z")]
        let before = Fixture.claudeInput(now: "2026-12-24T04:00:00Z", used: 20, resets: resets)
        let after = Fixture.claudeInput(now: "2026-12-25T07:40:00Z", used: 60, resets: resets)

        XCTAssertTrue(PacePlanner.movedAnchors(from: before, to: after).isEmpty)
    }

    func testNewWindowStartsAtZeroAndDropsTheOldAnchors() throws {
        let before = Fixture.claudeInput(now: "2026-12-29T03:50:00Z", resets: [Fixture.weekly("2026-12-29T03:55:00Z")])
        var after = Fixture.claudeInput(now: "2026-12-29T04:10:00Z", resetsAt: "2027-01-05T04:00:00Z")
        after.limits[.weekly]?.anchors = [.init(time: utc("2026-12-29T03:59:30Z"), value: 99, used: 80)]

        XCTAssertTrue(PacePlanner.movedAnchors(from: before, to: after).isEmpty)
        let weekly = try XCTUnwrap(PacePlanner.plan(after)[.weekly])
        XCTAssertEqual(weekly.anchor, .init(time: utc("2026-12-29T04:00:00Z"), value: 0, used: 0))
    }

    func testUsingAFableOnlyResetAnchorsTheWeeklyLineAtItsRealUsage() throws {
        let before = Fixture.claudeInput(
            now: "2026-12-24T03:55:00Z", used: 50, resets: [Fixture.fableOnly("2026-12-28T21:00:00Z")]
        )
        var after = Fixture.claudeInput(now: "2026-12-24T04:05:00Z")
        after.limits[.weekly]?.used = 10
        after.usedResets = [.init(usedAt: utc("2026-12-24T04:00:00Z"), kind: .fableOnly)]
        after = Fixture.applyingMovedAnchors(from: before, to: after)

        let plan = PacePlanner.plan(after)
        XCTAssertEqual(plan[.weekly]?.anchor, .init(time: utc("2026-12-24T04:00:00Z"), value: 10, used: 10))
        XCTAssertEqual(plan[.fable]?.anchor, .init(time: utc("2026-12-24T04:00:00Z"), value: 0, used: 0))
        XCTAssertEqual(try XCTUnwrap(plan[.weekly]).line.value(at: utc("2026-12-26T16:00:00Z")), 55, accuracy: 0.001)
        XCTAssertTrue(PacePlanner.movedAnchors(from: after, to: after).isEmpty)
    }

    // MARK: - R5: which window

    func testEqualClimbPicksTheLaterWindow() {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [Fixture.weekly("2027-01-04T21:00:00Z")])

        XCTAssertNil(plan[.weekly]?.plannedReset)
        XCTAssertEqual(plan[.weekly]?.nextPlannedReset?.target, utc("2027-01-01T16:00:00Z"))
    }

    func testAOneSecondResetTimeChangeDoesNotBreakATie() {
        let two = [Fixture.weekly("2027-01-03T12:00:00Z", id: "a"), Fixture.weekly("2027-01-04T12:00:00Z", id: "b")]
        let three = two + [Fixture.weekly("2027-01-02T12:00:00Z", id: "c")]
        let ends = ["2026-12-29T04:00:00Z", "2026-12-29T03:59:59Z"]
        for ends in [ends, ends.reversed()] {
            var previous = Fixture.claudeInput(now: "2026-12-23T03:55:00Z", resetsAt: ends[0], resets: two)
            XCTAssertEqual(PacePlanner.plan(previous)[.weekly]?.plannedReset?.itemID, "b")

            for step in 0..<6 {
                var current = Fixture.claudeInput(now: "2026-12-23T04:00:00Z", resetsAt: ends[step % 2], resets: three)
                current.now += Double(step) * 300
                for id in current.limits.keys { current.limits[id]?.anchors = previous.limits[id]?.anchors ?? [] }
                current = Fixture.applyingMovedAnchors(from: previous, to: current)
                XCTAssertEqual(PacePlanner.plan(current)[.weekly]?.plannedReset?.itemID, "a", "step \(step)")
                XCTAssertEqual(current.limits[.weekly]?.anchors.map(\.time), [utc("2026-12-23T04:00:00Z")], "step \(step)")
                previous = current
            }
        }
    }

    func testEqualExpiriesArePlacedInIDOrder() {
        for (expiry, next) in [("2026-12-29T13:00:00Z", "g#2"), ("2026-12-27T12:00:00Z", nil)] {
            let resets = ["g#1", "g#2"].map { Fixture.weekly(expiry, id: $0) }
            for order in [resets, resets.reversed()] {
                let plan = Fixture.claude(now: Fixture.windowStart, resets: order)
                XCTAssertEqual(plan[.weekly]?.plannedReset?.itemID, "g#1", "expires \(expiry)")
                XCTAssertEqual(plan[.weekly]?.nextPlannedReset?.itemID, next, "expires \(expiry)")
            }
        }
    }

    func testAWindowTakesOneClaudeResetOfEitherKind() {
        let plan = Fixture.claude(now: Fixture.windowStart, resets: [
            Fixture.weekly("2026-12-28T20:00:00Z"), Fixture.fableOnly("2026-12-28T21:00:00Z")
        ])

        XCTAssertEqual(plan[.weekly]?.plannedReset?.itemID, "weekly#1")
        XCTAssertNil(plan[.weekly]?.nextPlannedReset)
    }

    func testCodexCreditTakesAnEarlierWindowWhenItsOwnHasNoTarget() {
        let plan = PacePlanner.plan(Fixture.codexInput(
            now: "2026-12-21T20:21:25Z", resetsAt: "2026-12-27T03:00:00Z",
            resets: [Fixture.credit("2026-12-27T07:15:00Z")]
        ))
        XCTAssertEqual(plan[.weekly]?.plannedReset?.target, utc("2026-12-26T21:00:00Z"))
    }

    func testCodexCreditWithOnlyALateTargetGetsNoPlan() {
        let plan = PacePlanner.plan(Fixture.codexInput(now: "2026-12-21T20:21:25Z", resets: [
            Fixture.credit("2026-12-30T12:00:00Z", id: "credit#1"), Fixture.credit("2026-12-30T12:00:00Z", id: "credit#2")
        ]))

        XCTAssertNil(plan[.weekly]?.plannedReset)
        XCTAssertEqual(plan[.weekly]?.nextPlannedReset, .init(itemID: "credit#1", target: utc("2026-12-30T11:30:00Z")))
    }

    func testCodexTargetIsAtLeast30MinutesBeforeTheWindowEnd() {
        for (expiry, target) in [("2026-12-27T13:49:28Z", "2026-12-27T13:19:28Z"),
                                 ("2026-12-27T13:49:29Z", nil),
                                 ("2026-12-27T14:19:28Z", nil)] {
            let plan = PacePlanner.plan(Fixture.codexInput(
                now: "2026-12-21T20:21:25Z", resets: [Fixture.credit(expiry)]
            ))
            XCTAssertEqual(plan[.weekly]?.plannedReset?.target, target.map { utc($0) }, "expires \(expiry)")
        }

        let latest = utc("2026-12-27T13:19:28Z")
        for hour in 0..<(14 * 24) {
            let expiresAt = utc("2026-12-21T00:00:00Z").addingTimeInterval(Double(hour) * 3600)
            let resets = ["a", "b"].map {
                PacePlanner.ResetItem(id: $0, expiresAt: expiresAt, kind: .codexCredit)
            }
            let plan = PacePlanner.plan(Fixture.codexInput(now: "2026-12-20T14:00:00Z", resets: resets))
            guard let target = plan[.weekly]?.plannedReset?.target else { continue }
            XCTAssertLessThanOrEqual(target, latest, "expires \(expiresAt)")
        }
    }

    func testUsedCodexCreditDoesNotTakeTheWindowItStarted() {
        var input = Fixture.codexInput(now: "2026-12-20T14:00:00Z", resets: [Fixture.credit("2026-12-26T06:14:08Z")])
        input.usedResets = [.init(usedAt: utc("2026-12-20T13:49:28Z"), kind: .codexCredit)]

        XCTAssertEqual(PacePlanner.plan(input)[.weekly]?.plannedReset?.itemID, "credit")
    }

    // MARK: - R6: life cycle

    func testMissedResetIsPlacedAgainInTheNextWindow() throws {
        let plan = Fixture.claude(now: "2026-12-26T04:00:00Z", resets: [Fixture.weekly("2026-12-29T13:00:00Z")])
        let weekly = try XCTUnwrap(plan[.weekly])

        XCTAssertEqual(weekly.pace, 100)
        XCTAssertEqual(weekly.nextPlannedReset?.target, utc("2026-12-29T12:30:00Z"))
        XCTAssertEqual(weekly.line.value(at: utc("2026-12-29T04:00:00Z")), 100)
    }

    func testMissedFableOnlyResetHoldsTheWeeklyValue() {
        let plan = Fixture.claude(now: "2026-12-26T04:00:00Z", resets: [Fixture.fableOnly("2026-12-28T21:00:00Z")])

        XCTAssertEqual(try XCTUnwrap(plan[.weekly]).pace, 75, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(plan[.fable]).pace, 100, accuracy: 0.001)
    }

    func testMissedCodexCreditKeepsTheReportedWindow() throws {
        let plan = PacePlanner.plan(Fixture.codexInput(
            now: "2026-12-25T22:00:00Z", resets: [Fixture.credit("2026-12-26T06:14:08Z")]
        ))

        assertLine(try XCTUnwrap(plan[.weekly]), [
            ("2026-12-20T13:49:28Z", 0),
            ("2026-12-25T21:00:00Z", 100), ("2026-12-26T06:14:08Z", 100),
            ("2026-12-26T06:14:08Z", 81.197),
            ("2026-12-27T13:49:28Z", 100), ("2026-12-27T13:49:28Z", 0),
            ("2027-01-03T13:49:28Z", 100)
        ])
    }

    func testEndedWindowHasNoLine() {
        XCTAssertTrue(Fixture.claude(now: "2026-12-29T04:00:00Z", resets: []).isEmpty)
    }

    func testWindowsThatDifferByASecondShareTheirTarget() {
        var input = Fixture.claudeInput(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-25T07:59:00Z")])
        input.limits[.fable] = Fixture.limit(resetsAt: "2026-12-29T03:59:59Z")

        let plan = PacePlanner.plan(input)
        XCTAssertEqual(plan[.fable]?.plannedReset, plan[.weekly]?.plannedReset)
        XCTAssertNotNil(plan[.fable]?.plannedReset)
    }

    func testAOneSecondResetTimeChangeKeepsTheAnchor() {
        let anchor = PacePlanner.Anchor(time: utc("2026-12-24T04:00:00Z"), value: 40, used: 20)
        for resetsAt in ["2026-12-29T03:59:59Z", "2026-12-29T04:00:00Z"] {
            var input = Fixture.claudeInput(now: "2026-12-25T04:00:00Z", resetsAt: resetsAt)
            input.limits[.weekly]?.anchors = [anchor]
            XCTAssertEqual(PacePlanner.plan(input)[.weekly]?.anchor, anchor)
        }
    }
}
