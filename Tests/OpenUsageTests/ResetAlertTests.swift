import XCTest
@testable import OpenUsage

/// Which planned reset deserves a "Use Your Reset" alert, and what the alert says.
final class ResetAlertTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    /// Target 25 Dec 07:29 UTC, 30 minutes before the expiry.
    private let weekly = Fixture.weekly("2026-12-25T07:59:00Z")
    private let beforeTarget = "2026-12-24T12:00:00Z"
    private let afterTarget = "2026-12-25T07:40:00Z"

    private func claude(
        weekly: Double = 0, fable: Double = 0, resets: [PacePlanner.ResetItem]
    ) -> PacePlanner.Input {
        var input = Fixture.claudeInput(now: beforeTarget, resets: resets)
        input.limits[.weekly]?.used = weekly
        input.limits[.fable]?.used = fable
        return input
    }

    private func codex(used: Double, resets: [PacePlanner.ResetItem]) -> PacePlanner.Input {
        var input = Fixture.codexInput(now: "2026-12-21T12:00:00Z", resets: resets)
        input.limits[.weekly]?.used = used
        return input
    }

    private func alert(
        _ input: PacePlanner.Input, at now: String, uses: [UsageHistoryRecord.ResetUsed] = [],
        delivered: [DeliveredResetAlert] = []
    ) -> ResetAlert? {
        ResetAlert.due(
            for: .init(cardID: "claude", input: input, uses: uses), delivered: delivered, now: utc(now)
        )
    }

    private func body(_ input: PacePlanner.Input, at now: String) -> String? {
        alert(input, at: now)?.body(
            now: utc(now), calendar: Fixture.paris, timeFormat: .twentyFourHour, locale: Locale(identifier: "en_US")
        )
    }

    private func use(at time: String, itemID: String?) -> UsageHistoryRecord.ResetUsed {
        .init(at: utc(time), cardID: "claude", itemID: itemID, resources: [])
    }

    // MARK: - When it fires

    func testNothingIsDueBeforeTheTargetWithQuotaLeft() {
        XCTAssertNil(alert(claude(weekly: 99, fable: 99, resets: [weekly]), at: beforeTarget))
        XCTAssertNil(alert(claude(resets: [weekly]), at: "2026-12-25T07:28:59Z"))
    }

    func testItIsDueFromTheTargetUntilTheExpiry() {
        let input = claude(weekly: 40, resets: [weekly])

        XCTAssertEqual(alert(input, at: "2026-12-25T07:29:00Z")?.trigger, .targetPassed)
        XCTAssertEqual(alert(input, at: "2026-12-25T07:58:59Z")?.trigger, .targetPassed)
        XCTAssertNil(alert(input, at: "2026-12-25T07:59:00Z"))
    }

    func testItIsDueWhenTheRowReadsOneHundredPercent() {
        XCTAssertEqual(alert(claude(weekly: 100, resets: [weekly]), at: beforeTarget)?.trigger, .limitReached)
        XCTAssertEqual(alert(claude(weekly: 99.6, resets: [weekly]), at: beforeTarget)?.trigger, .limitReached)
        XCTAssertNil(alert(claude(weekly: 99.4, resets: [weekly]), at: beforeTarget))
    }

    func testAFullLimitWithoutAResetPlannedInItsWindowIsNotDue() {
        XCTAssertNil(alert(claude(weekly: 100, resets: []), at: beforeTarget))
        let nextWindow = codex(used: 100, resets: [Fixture.credit("2026-12-30T12:00:00Z")])
        XCTAssertNil(alert(nextWindow, at: "2026-12-24T12:00:00Z"))
    }

    func testAResetThatExpiresBetweenRefreshesDoesNotMakeTheNextOneDue() {
        let input = claude(weekly: 40, resets: [
            Fixture.weekly("2026-12-26T12:00:00Z", id: "first"), Fixture.weekly("2026-12-27T12:00:00Z", id: "second")
        ])

        XCTAssertEqual(alert(input, at: "2026-12-26T11:59:00Z")?.reset.id, "first")
        XCTAssertNil(alert(input, at: "2026-12-26T12:05:00Z"))
    }

    func testADeliveredAlertIsNotDueAgainForItsCard() {
        let input = claude(weekly: 100, resets: [weekly])
        func delivered(cardID: String, itemID: String) -> [DeliveredResetAlert] {
            [.init(cardID: cardID, itemID: itemID, expiresAt: weekly.expiresAt)]
        }

        XCTAssertNil(alert(input, at: beforeTarget, delivered: delivered(cardID: "claude", itemID: weekly.id)))
        XCTAssertNil(alert(input, at: afterTarget, delivered: delivered(cardID: "claude", itemID: weekly.id)))
        XCTAssertNotNil(alert(input, at: beforeTarget, delivered: delivered(cardID: "claude@2", itemID: weekly.id)))
        XCTAssertNotNil(alert(input, at: beforeTarget, delivered: delivered(cardID: "claude", itemID: "weekly#2")))
    }

    func testAResetThatWasUsedIsNotDue() {
        let input = claude(weekly: 100, resets: [weekly])

        XCTAssertNil(alert(input, at: beforeTarget, uses: [use(at: "2026-12-23T12:00:00Z", itemID: weekly.id)]))
        XCTAssertNotNil(alert(input, at: beforeTarget, uses: [use(at: "2026-12-23T12:00:00Z", itemID: "weekly#0")]))
    }

    func testNothingIsDueWhileTheMetersMayLagBehindAUse() {
        let input = claude(weekly: 100, resets: [weekly])

        XCTAssertNil(alert(input, at: beforeTarget, uses: [use(at: "2026-12-24T11:55:00Z", itemID: "other")]))
        XCTAssertNil(alert(input, at: "2026-12-24T12:30:00Z", uses: [use(at: "2026-12-24T12:01:00Z", itemID: nil)]))
        XCTAssertNotNil(alert(input, at: beforeTarget, uses: [use(at: "2026-12-24T11:50:00Z", itemID: "other")]))
    }

    // MARK: - What it says

    func testAWeeklyResetNamesTheLimitThatIsFull() {
        XCTAssertEqual(
            body(claude(weekly: 100, resets: [weekly]), at: beforeTarget),
            "Claude weekly is at 100%. Use your weekly reset before Fri 08:59."
        )
        XCTAssertEqual(
            body(claude(fable: 100, resets: [weekly]), at: beforeTarget),
            "Claude Fable is at 100%. Use your weekly reset before Fri 08:59."
        )
        XCTAssertEqual(
            body(claude(weekly: 40, resets: [weekly]), at: afterTarget),
            "Use your Claude weekly reset before Fri 08:59."
        )
    }

    func testAFableResetNamesFableFirst() {
        let fable = Fixture.fableOnly("2026-12-25T07:59:00Z")

        XCTAssertEqual(
            body(claude(weekly: 100, fable: 100, resets: [fable]), at: beforeTarget),
            "Claude Fable is at 100%. Use your Fable reset before Fri 08:59."
        )
        XCTAssertEqual(
            body(claude(weekly: 100, fable: 60, resets: [fable]), at: beforeTarget),
            "Claude weekly is at 100%. Use your Fable reset before Fri 08:59."
        )
        XCTAssertEqual(
            body(claude(resets: [fable]), at: afterTarget), "Use your Claude Fable reset before Fri 08:59."
        )
    }

    func testACodexCredit() {
        let credit = Fixture.credit("2026-12-26T06:14:08Z")

        XCTAssertEqual(
            body(codex(used: 100, resets: [credit]), at: "2026-12-24T12:00:00Z"),
            "Codex weekly is at 100%. Use your reset credit before Sat 07:14."
        )
        XCTAssertEqual(
            body(codex(used: 30, resets: [credit]), at: "2026-12-25T21:00:00Z"),
            "Use your Codex reset credit before Sat 07:14."
        )
    }

    func testAFullLimitAfterTheTargetSaysItIsFull() {
        XCTAssertEqual(alert(claude(weekly: 100, resets: [weekly]), at: afterTarget)?.trigger, .limitReached)
    }

    func testAnExpiryAWeekAwayShowsItsDate() {
        let input = claude(weekly: 100, resets: [Fixture.weekly("2026-12-29T13:00:00Z")])

        XCTAssertEqual(
            body(input, at: "2026-12-22T12:00:00Z"),
            "Claude weekly is at 100%. Use your weekly reset before Dec 29 at 14:00."
        )
        XCTAssertEqual(
            body(input, at: "2026-12-23T12:00:00Z"),
            "Claude weekly is at 100%. Use your weekly reset before Tue 14:00."
        )
    }
}
