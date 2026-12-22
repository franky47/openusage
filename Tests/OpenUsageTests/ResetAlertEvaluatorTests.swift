import XCTest
@testable import OpenUsage

@MainActor
final class ResetAlertEvaluatorTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    private final class Outbox {
        var posts: [(idPrefix: String, title: String, subtitle: String, body: String)] = []
        var delivers = true
    }

    private let atOneHundred = "2026-12-24T12:00:00Z"
    private let outbox = Outbox()

    private func makeDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "ResetAlertEvaluatorTests.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func card(
        _ id: String = "claude", used: Double = 100, expiry: String = "2026-12-25T07:59:00Z",
        resetsAt: String = "2026-12-29T04:00:00Z", readAt: String = "2026-12-24T12:00:00Z"
    ) -> ResetAlert.Card {
        .init(
            cardID: id,
            input: Fixture.claudeInput(
                now: readAt, resetsAt: resetsAt, used: used, resets: [Fixture.weekly(expiry)]
            ),
            uses: []
        )
    }

    private func evaluate(
        _ evaluator: ResetAlertEvaluator, cards: [ResetAlert.Card], at now: String
    ) async {
        await evaluator.evaluate(cards: cards, now: utc(now), cardName: { "Name of \($0)" }) { [outbox] in
            outbox.posts.append(($0, $1, $2, $3))
            return outbox.delivers
        }
    }

    func testOneAlertForBothClaudeLines() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())

        await evaluate(evaluator, cards: [card()], at: atOneHundred)
        await evaluate(evaluator, cards: [card()], at: "2026-12-25T07:40:00Z")

        XCTAssertEqual(outbox.posts.count, 1)
        XCTAssertEqual(outbox.posts.first?.idPrefix, "claude.useYourReset")
        XCTAssertEqual(outbox.posts.first?.title, "Use Your Reset")
        XCTAssertEqual(outbox.posts.first?.subtitle, "Name of claude Weekly")
        XCTAssertEqual(outbox.posts.first?.body.hasPrefix("Claude weekly is at 100%."), true)
    }

    func testARestartDoesNotRepeatAnAlert() async {
        let defaults = makeDefaults()
        await evaluate(ResetAlertEvaluator(defaults: defaults), cards: [card()], at: atOneHundred)
        await evaluate(ResetAlertEvaluator(defaults: defaults), cards: [card()], at: atOneHundred)

        XCTAssertEqual(outbox.posts.count, 1)
    }

    func testEachCardAlertsForItself() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card(), card("claude@2")], at: atOneHundred)
        await evaluate(evaluator, cards: [card(), card("claude@2")], at: atOneHundred)

        XCTAssertEqual(outbox.posts.map(\.idPrefix), ["claude.useYourReset", "claude@2.useYourReset"])
    }

    func testAnAlertThatWasNotDeliveredIsSentAgain() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        outbox.delivers = false
        await evaluate(evaluator, cards: [card()], at: atOneHundred)
        outbox.delivers = true
        await evaluate(evaluator, cards: [card()], at: atOneHundred)
        await evaluate(evaluator, cards: [card()], at: atOneHundred)

        XCTAssertEqual(outbox.posts.count, 2)
    }

    func testDeliveredAlertsAreForgottenOnceTheirResetExpired() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card()], at: atOneHundred)

        let before = "2026-12-25T07:58:00Z"
        await evaluate(evaluator, cards: [card(readAt: before)], at: before)
        XCTAssertEqual(evaluator.delivered.map(\.itemID), ["weekly#1"])

        let expiry = "2026-12-25T07:59:00Z"
        await evaluate(evaluator, cards: [card(readAt: expiry)], at: expiry)
        XCTAssertEqual(evaluator.delivered, [])
    }

    func testAnAbsentCardKeepsItsDeliveredAlertsFor35DaysAfterTheExpiry() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card()], at: atOneHundred)

        await evaluate(evaluator, cards: [], at: "2027-01-29T07:59:00Z")
        XCTAssertEqual(evaluator.delivered.map(\.itemID), ["weekly#1"])

        await evaluate(evaluator, cards: [], at: "2027-01-29T08:00:00Z")
        XCTAssertEqual(evaluator.delivered, [])
    }

    func testAResetExtendedWhileItsCardWasAbsentDoesNotAlertAgain() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card()], at: atOneHundred)
        await evaluate(evaluator, cards: [], at: "2026-12-25T12:00:00Z")

        let back = "2026-12-26T12:00:00Z"
        await evaluate(evaluator, cards: [card(expiry: "2026-12-28T21:00:00Z", readAt: back)], at: back)

        XCTAssertEqual(outbox.posts.count, 1)
    }

    func testAResetExtendedSinceTheLastReadDoesNotAlertAgain() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card()], at: atOneHundred)

        let back = "2026-12-26T12:00:00Z"
        await evaluate(evaluator, cards: [card()], at: back)
        await evaluate(evaluator, cards: [card(expiry: "2026-12-28T21:00:00Z", readAt: back)], at: back)

        XCTAssertEqual(outbox.posts.count, 1)
    }

    func testAnExtendedResetDoesNotAlertAgain() async {
        let evaluator = ResetAlertEvaluator(defaults: makeDefaults())
        await evaluate(evaluator, cards: [card()], at: atOneHundred)

        let extended = card(expiry: "2026-12-28T21:00:00Z")
        await evaluate(evaluator, cards: [extended], at: "2026-12-25T07:00:00Z")
        await evaluate(evaluator, cards: [extended], at: "2026-12-26T12:00:00Z")

        XCTAssertEqual(outbox.posts.count, 1)
    }
}
