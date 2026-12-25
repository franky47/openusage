import XCTest
@testable import OpenUsage

@MainActor
final class DefaultLoginWatchTests: XCTestCase {
    private let cards = ["claude": "acct-a|org", "claude@ab12cd34": "acct-b|org"]
    private var login: DefaultAccountObserver.Outcome = .resolved(identityKey: "acct-a|org", label: nil, anchor: "~")
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeWatch(_ defaults: UserDefaults, cards: [String: String]? = nil) -> DefaultLoginWatch {
        DefaultLoginWatch(
            identityKeysByCard: cards ?? self.cards, defaults: defaults,
            observe: { [unowned self] in self.login }, now: { [unowned self] in self.now }
        )
    }

    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "DefaultLoginWatchTests.\(UUID().uuidString)")!
    }

    func testTheCardOfTheCurrentLoginIsTheClaudeCard() {
        let watch = makeWatch(makeDefaults())

        XCTAssertEqual(watch.claudeLogin(), .card("claude"))
        login = .resolved(identityKey: "acct-b|org", label: nil, anchor: "~")
        XCTAssertEqual(watch.claudeLogin(), .card("claude@ab12cd34"))
    }

    func testALoginWithoutACardSaysSo() {
        login = .resolved(identityKey: "acct-c|org", label: nil, anchor: "~")

        XCTAssertEqual(makeWatch(makeDefaults()).claudeLogin(), .noCard)
    }

    func testASwapMarksWhenTheNewLoginTookOver() {
        let watch = makeWatch(makeDefaults())
        _ = watch.claudeLogin()
        XCTAssertEqual(watch.changedAt, now, "with no login on record, older readings could be anyone's")

        now = now.addingTimeInterval(60)
        login = .resolved(identityKey: "acct-b|org", label: nil, anchor: "~")
        _ = watch.claudeLogin()

        XCTAssertEqual(watch.changedAt, now)
    }

    /// The swap can happen while OpenUsage is closed; its readings from before then belong to the old login.
    func testASwapBetweenLaunchesCountsFromTheFirstPost() {
        let defaults = makeDefaults()
        _ = makeWatch(defaults).claudeLogin()

        login = .resolved(identityKey: "acct-b|org", label: nil, anchor: "~")
        let relaunched = makeWatch(defaults)
        _ = relaunched.claudeLogin()

        XCTAssertEqual(relaunched.changedAt, now)
    }

    func testTheSameLoginKeepsItsTime() {
        let watch = makeWatch(makeDefaults())
        _ = watch.claudeLogin()
        let firstSeen = now
        now = now.addingTimeInterval(600)
        _ = watch.claudeLogin()

        XCTAssertEqual(watch.changedAt, firstSeen)
    }

    func testTheSwitchTimeSurvivesARelaunch() {
        let defaults = makeDefaults()
        let watch = makeWatch(defaults)
        _ = watch.claudeLogin()
        now = now.addingTimeInterval(60)
        login = .resolved(identityKey: "acct-b|org", label: nil, anchor: "~")
        _ = watch.claudeLogin()
        let switchedAt = now

        now = now.addingTimeInterval(600)
        let relaunched = makeWatch(defaults)
        _ = relaunched.claudeLogin()

        XCTAssertEqual(relaunched.changedAt, switchedAt)
    }

    /// A trip through a login without a card is still a switch: back on A, the other login's readings must go.
    func testALoginWithoutACardStillCountsAsASwitch() {
        let watch = makeWatch(makeDefaults())
        _ = watch.claudeLogin()
        now = now.addingTimeInterval(60)
        login = .resolved(identityKey: "acct-c|org", label: nil, anchor: "~")
        _ = watch.claudeLogin()
        now = now.addingTimeInterval(60)
        login = .resolved(identityKey: "acct-a|org", label: nil, anchor: "~")

        XCTAssertEqual(watch.claudeLogin(), .card("claude"))
        XCTAssertEqual(watch.changedAt, now)
    }

    /// One bare card follows whoever is signed in, so no account can be ruled out.
    func testWithoutNamedClaudeAccountsTheLoginIsUnknown() {
        let watch = makeWatch(makeDefaults(), cards: [:])

        XCTAssertNil(watch.claudeLogin())
    }

    func testAnUnreadableLoginIsUnknown() {
        login = .unresolved(reason: "test")

        XCTAssertNil(makeWatch(makeDefaults()).claudeLogin())
    }

    func testReadingsFromBeforeTheSwapAreDropped() {
        let watch = makeWatch(makeDefaults())
        _ = watch.claudeLogin()
        now = now.addingTimeInterval(60)
        login = .resolved(identityKey: "acct-b|org", label: nil, anchor: "~")
        _ = watch.claudeLogin()
        let request = LocalLimitsPush.Request(cardID: "claude@ab12cd34", source: nil, limits: [
            "weekly": PushedLimit(used: 99, limit: 100, resetsAt: nil, observedAt: now.addingTimeInterval(-1)),
            "fable": PushedLimit(used: 3, limit: 100, resetsAt: nil, observedAt: now.addingTimeInterval(1))
        ])

        XCTAssertEqual(watch.droppingReadingsFromAnEarlierLogin(request).limits.keys.sorted(), ["fable"])
    }
}
