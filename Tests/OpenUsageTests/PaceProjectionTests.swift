import XCTest
@testable import OpenUsage

final class PaceProjectionTests: XCTestCase {
    private let windowStart = "2026-12-20T04:00:00Z"
    private let now = "2026-12-23T04:00:00Z"
    private let target = "2026-12-25T04:00:00Z"

    // MARK: - Rate

    func testTheRateIsTheUseOfTheLastDay() throws {
        let projection = try XCTUnwrap(project([
            ("2026-12-21T04:00:00Z", 0), ("2026-12-22T04:00:00Z", 10), ("2026-12-22T16:00:00Z", 15)
        ], used: 20))

        XCTAssertEqual(projection.ratePerDay, 10, accuracy: 0.001)
        assertEnd(projection, "2026-12-25T04:00:00Z", 40)
    }

    func testAYoungWindowGivesTheRateSinceItsFirstReading() throws {
        let projection = try XCTUnwrap(project(
            [("2026-12-20T04:00:00Z", 5), ("2026-12-20T16:00:00Z", 10)],
            used: 14, now: "2026-12-20T20:00:00Z", windowStart: "2026-12-20T02:00:00Z"
        ))

        XCTAssertEqual(projection.ratePerDay, 13.5, accuracy: 0.001)
    }

    func testAGapInTheReadingsGivesTheRateSinceTheFirstReadingOfTheLastDay() throws {
        let projection = try XCTUnwrap(project([("2026-12-21T04:00:00Z", 0), ("2026-12-22T16:00:00Z", 15)], used: 20))

        XCTAssertEqual(projection.ratePerDay, 10, accuracy: 0.001)
    }

    func testNoUseGivesAFlatLineToTheTarget() throws {
        let projection = try XCTUnwrap(project([("2026-12-22T04:00:00Z", 30)], used: 30))

        XCTAssertEqual(projection.ratePerDay, 0)
        assertEnd(projection, target, 30)
        XCTAssertEqual(projection.unused, 70)
    }

    // MARK: - Resets

    func testReadingsFromBeforeTheWindowStartDoNotCount() throws {
        let projection = try XCTUnwrap(project(
            [("2026-12-21T20:00:00Z", 80), ("2026-12-22T04:00:00Z", 0), ("2026-12-22T16:00:00Z", 6)],
            used: 12, windowStart: "2026-12-22T04:00:00Z"
        ))

        XCTAssertEqual(projection.ratePerDay, 12, accuracy: 0.001)
    }

    func testReadingsFromBeforeAFallInUsageDoNotCount() throws {
        let projection = try XCTUnwrap(project(
            [("2026-12-22T04:00:00Z", 40), ("2026-12-22T10:00:00Z", 50), ("2026-12-22T16:00:00Z", 2)], used: 8
        ))

        XCTAssertEqual(projection.ratePerDay, 12, accuracy: 0.001)
    }

    // MARK: - Limit

    func testTheLineStopsAt100PercentWhenItGetsThereBeforeTheTarget() throws {
        let projection = try XCTUnwrap(project([("2026-12-22T04:00:00Z", 30)], used: 60))

        assertEnd(projection, "2026-12-24T12:00:00Z", 100)
        XCTAssertTrue(projection.reachesLimit)
    }

    func testAFullLimitIsReachedNow() throws {
        let projection = try XCTUnwrap(project([("2026-12-22T04:00:00Z", 90)], used: 100))

        assertEnd(projection, now, 100)
        XCTAssertEqual(projection.unused, 0)
    }

    func testALimitThatStaysFullIsReachedNow() throws {
        let projection = try XCTUnwrap(project([("2026-12-22T16:00:00Z", 100)], used: 100))

        assertEnd(projection, now, 100)
        XCTAssertTrue(projection.reachesLimit)
    }

    func testReaching100PercentRightAtTheTargetIsNotReachingTheLimitEarly() throws {
        let projection = try XCTUnwrap(project([("2026-12-22T04:00:00Z", 10)], used: 40))

        assertEnd(projection, target, 100)
        XCTAssertFalse(projection.reachesLimit)
        XCTAssertEqual(projection.unused, 0, accuracy: 0.001)
    }

    // MARK: - Too little data

    func testLessThanSixHoursOfReadingsGiveNoProjection() {
        XCTAssertNil(project([("2026-12-22T22:00:01Z", 0)], used: 5))
        XCTAssertNil(project([], used: 5))
    }

    func testSixHoursOfReadingsAreEnough() {
        XCTAssertNotNil(project([("2026-12-22T22:00:00Z", 0)], used: 5))
    }

    func testAFallInUsageAtTheLastReadingGivesNoProjection() {
        XCTAssertNil(project([("2026-12-22T04:00:00Z", 40)], used: 5))
    }

    func testATargetThatPassedGivesNoProjection() {
        XCTAssertNil(project([("2026-12-22T04:00:00Z", 40)], used: 50, target: now))
    }

    // MARK: - Target

    func testTheTargetIsThePlannedResetElseTheWindowReset() throws {
        let window = PacePlanner.Window(resetsAt: utc("2026-12-29T04:00:00Z"), period: PacePlannerFixture.week)
        let planned = PacePlannerFixture.claude(
            now: now, resets: [PacePlannerFixture.weekly("2026-12-25T07:59:00Z")]
        )[.weekly]
        let plain = PacePlanner.LimitPlan(plainWindow: window, at: utc(now))
        let missed = PacePlannerFixture.claude(
            now: "2026-12-25T07:40:00Z", resets: [PacePlannerFixture.weekly("2026-12-25T07:59:00Z")]
        )[.weekly]

        XCTAssertEqual(PaceProjection.target(of: try XCTUnwrap(planned), window: window, now: utc(now)),
                       utc("2026-12-25T07:29:00Z"))
        XCTAssertEqual(PaceProjection.target(of: try XCTUnwrap(plain), window: window, now: utc(now)),
                       window.resetsAt)
        XCTAssertEqual(
            PaceProjection.target(of: try XCTUnwrap(missed), window: window, now: utc("2026-12-25T07:40:00Z")),
            window.resetsAt
        )
    }

    // MARK: - Fixtures

    private func project(
        _ readings: [(time: String, value: Double)], used: Double, now: String? = nil,
        windowStart: String? = nil, target: String? = nil
    ) -> PaceProjection? {
        let now = now ?? self.now
        return PaceProjection(
            readings: readings.map { .init(time: utc($0.time), value: $0.value) },
            used: .init(time: utc(now), value: used),
            windowStart: utc(windowStart ?? self.windowStart),
            target: utc(target ?? self.target)
        )
    }

    private func assertEnd(
        _ projection: PaceProjection, _ time: String, _ value: Double,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(projection.end.time.timeIntervalSince1970, utc(time).timeIntervalSince1970, accuracy: 1,
                       file: file, line: line)
        XCTAssertEqual(projection.end.value, value, accuracy: 0.001, file: file, line: line)
    }
}
