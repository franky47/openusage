import XCTest
@testable import OpenUsage

@MainActor
final class PushedLimitsTests: XCTestCase {
    private let readAt = OpenUsageISO8601.date(from: "2026-12-24T13:00:00.000Z")!
    private let resetsAt = OpenUsageISO8601.date(from: "2026-12-29T04:00:00.000Z")!
    private let now = OpenUsageISO8601.date(from: "2026-12-24T18:00:00.000Z")!
    private let descriptors = ClaudeProvider().widgetDescriptors

    private func snapshot(held: Bool = false, observedAt: Date? = nil) -> ProviderSnapshot {
        var snapshot = ProviderSnapshot(
            providerID: "claude",
            displayName: "Claude",
            lines: [
                .progress(label: "Weekly", used: 75, limit: 100, format: .percent,
                          resetsAt: resetsAt, periodDurationMs: MetricPeriod.weekMs),
                .progress(label: "Fable", used: 54, limit: 100, format: .percent,
                          resetsAt: resetsAt, periodDurationMs: MetricPeriod.weekMs)
            ],
            refreshedAt: readAt
        )
        snapshot.limitsAreHeld = held
        snapshot.limitsObservedAt = observedAt
        return snapshot
    }

    private func pushed(_ used: Double, at time: String) -> PushedLimit {
        PushedLimit(used: used, limit: 100, resetsAt: resetsAt, observedAt: OpenUsageISO8601.date(from: time)!)
    }

    func testNewerReadingReplacesTheRow() {
        let result = snapshot().applying(["weekly": pushed(85, at: "2026-12-24T17:41:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, ["weekly"])
        XCTAssertEqual(
            result.snapshot.line(label: "Weekly"),
            .progress(label: "Weekly", used: 85, limit: 100, format: .percent,
                      resetsAt: resetsAt, periodDurationMs: MetricPeriod.weekMs)
        )
        XCTAssertEqual(result.snapshot.line(label: "Fable"), snapshot().line(label: "Fable"))
    }

    func testOlderReadingLeavesTheRow() {
        let result = snapshot().applying(["weekly": pushed(74, at: "2026-12-24T11:47:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, [])
        XCTAssertEqual(result.snapshot, snapshot())
    }

    func testHeldSnapshotComparesWithItsReadingNotTheRefresh() {
        let held = snapshot(held: true, observedAt: readAt)
        let older = held.applying(["weekly": pushed(74, at: "2026-12-24T11:47:00.000Z")], descriptors: descriptors, now: now)
        let newer = held.applying(["weekly": pushed(85, at: "2026-12-24T17:41:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(older.applied, [])
        XCTAssertEqual(newer.applied, ["weekly"])
    }

    func testAppliedReadingsMakeTheSnapshotLiveWhenTheyCoverEveryRow() {
        let result = snapshot(held: true, observedAt: readAt).applying([
            "weekly": pushed(85, at: "2026-12-24T17:41:00.000Z"),
            "fable": pushed(71, at: "2026-12-24T17:40:00.000Z")
        ], descriptors: descriptors, now: now)

        XCTAssertFalse(result.snapshot.limitsAreHeld)
        XCTAssertEqual(result.snapshot.limitsObservedAt, OpenUsageISO8601.date(from: "2026-12-24T17:40:00.000Z"))
    }

    func testPartialPushLeavesTheSnapshotHeld() {
        let held = snapshot(held: true, observedAt: readAt)
        let result = held.applying(["weekly": pushed(85, at: "2026-12-24T17:41:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, ["weekly"])
        XCTAssertTrue(result.snapshot.limitsAreHeld)
        XCTAssertEqual(result.snapshot.limitsObservedAt, readAt)
    }

    func testHeldSnapshotWithoutAReadingTimeTakesAnyReading() {
        let result = snapshot(held: true)
            .applying(["weekly": pushed(74, at: "2026-12-24T11:47:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, ["weekly"])
    }

    func testCardWithLimitRowsGetsNoNewRow() {
        let result = snapshot().applying(["session": pushed(10, at: "2026-12-24T17:41:00.000Z")], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, [])
    }

    func testRateLimitedBadgeTakesPushedRowsWithTheirWindow() {
        var badge = ProviderSnapshot(
            providerID: "claude", displayName: "Claude",
            lines: [.badge(label: "Status", text: "Rate limited")], refreshedAt: readAt
        )
        badge.limitsAreHeld = true
        var weekly = pushed(3, at: "2026-12-24T17:30:00.000Z")
        weekly.windowSeconds = 604_800

        let result = badge.applying(["weekly": weekly], descriptors: descriptors, now: now)

        XCTAssertEqual(result.applied, ["weekly"])
        XCTAssertFalse(result.snapshot.limitsAreHeld)
        XCTAssertEqual(
            result.snapshot.line(label: "Weekly"),
            .progress(label: "Weekly", used: 3, limit: 100, format: .percent,
                      resetsAt: resetsAt, periodDurationMs: MetricPeriod.weekMs)
        )
    }

    func testReadingOfAWindowThatHasResetIsLeftOut() {
        let result = snapshot(held: true, observedAt: readAt)
            .applying(["weekly": pushed(90, at: "2026-12-24T17:41:00.000Z")], descriptors: descriptors, now: resetsAt)

        XCTAssertEqual(result.applied, [])
    }

    func testTargetsAreProgressConsumptionLimits() {
        XCTAssertEqual(PushedLimit.targets(in: descriptors).map(\.key), ["session", "weekly", "fable", "sonnet"])
    }
}
