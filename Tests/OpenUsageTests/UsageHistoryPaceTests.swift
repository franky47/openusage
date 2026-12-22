import XCTest
@testable import OpenUsage

/// What each refresh plans, and the `pace` and `anchor` records it writes. Claude's window runs from
/// 22 Dec 04:00 to 29 Dec 04:00 UTC, on a Paris calendar.
@MainActor
final class UsageHistoryPaceTests: XCTestCase {
    private var directory: URL!
    private var clock: TestClock!
    private let weeklyReset = RateLimitReset(id: "g#1", expiresAt: utc("2026-12-25T07:59:00Z"), type: .weekly)
    /// Planned from the window start, its target is 25 Dec 16:00.
    private let lateReset = RateLimitReset(id: "late#1", expiresAt: utc("2026-12-28T21:00:00Z"), type: .weekly)
    private let windowStart = utc(PacePlannerFixture.windowStart)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageHistoryPaceTests.\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(utc("2026-12-24T04:00:00Z"))
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    func testAPointCarriesThePlannedPace() async throws {
        let store = await makeStore()
        record(store, weekly: 30, fable: 40, resets: [weeklyReset])

        for resource in ["weekly", "fable"] {
            let point = try XCTUnwrap(points(store, resource).last)
            XCTAssertEqual(try XCTUnwrap(point.pace), 63.59, accuracy: 0.005)
            XCTAssertEqual(try XCTUnwrap(point.plain), 28.57, accuracy: 0.005)
        }
        XCTAssertEqual(anchors(store), [], "the reset was not seen to appear")
        XCTAssertEqual(plan(store)?.plannedReset?.target, utc("2026-12-25T07:29:00Z"))
    }

    func testAResetOfUnknownTypePlansNothing() async throws {
        let store = await makeStore()
        record(store, weekly: 30, resets: [.init(id: "g#1", expiresAt: weeklyReset.expiresAt, type: .unknown)])

        let point = try XCTUnwrap(points(store, "weekly").last)
        XCTAssertEqual(point.pace, point.plain)
        XCTAssertNil(plan(store)?.plannedReset)
    }

    func testAResetThatAppearsWritesOneAnchorPerLimit() async throws {
        let store = await makeStore()
        record(store, weekly: 20, fable: 30, resets: [])
        advance(minutes: 5)
        record(store, weekly: 21, fable: 31, resets: [weeklyReset])
        advance(minutes: 5)
        record(store, weekly: 21, fable: 31, resets: [weeklyReset])

        XCTAssertEqual(Set(anchors(store).map(\.resource)), ["weekly", "fable"])
        XCTAssertEqual(anchors(store).count, 2)
        let anchor = try XCTUnwrap(anchors(store).first { $0.resource == "weekly" })
        XCTAssertEqual(anchor.at, utc("2026-12-24T04:05:00Z"))
        XCTAssertEqual(anchor.value, 28.62, accuracy: 0.005)
        XCTAssertEqual(anchor.used, 21)

        let line = try XCTUnwrap(try lines("2026-12.jsonl").first { $0.contains(#""kind":"anchor""#) })
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["kind", "at", "cardId", "resource", "value", "used"])
    }

    func testAResetThatAppearsAfterAnAnswerWithNoneKeepsThePaceValue() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-25T10:00:00Z"))
        record(store, weekly: 20, hasNoResets: true)
        XCTAssertEqual(resetItems(store), [[]])
        advance(minutes: 5)
        record(store, weekly: 21, resets: [.init(id: "g#1", expiresAt: utc("2026-12-27T12:00:00Z"), type: .weekly)])

        XCTAssertEqual(anchors(store).map(\.at), [clock.now])
        let point = try XCTUnwrap(points(store, "weekly").last)
        XCTAssertEqual(try XCTUnwrap(point.pace), try XCTUnwrap(point.plain), accuracy: 0.001)
        XCTAssertGreaterThan(try XCTUnwrap(plan(store)?.plannedReset?.target), clock.now)
    }

    func testOnlyAnAnswerWithNoneEndsThePlanOfAReset() async throws {
        let store = await makeStore()
        record(store, weekly: 30, resets: [weeklyReset])
        advance(minutes: 5)
        record(store, weekly: 30)
        XCTAssertEqual(plan(store)?.plannedReset?.itemID, "g#1", "the lookup failed")
        XCTAssertEqual(resetItems(store), [[weeklyReset]])
        advance(minutes: 5)
        record(store, weekly: 30, hasNoResets: true)
        advance(minutes: 5)
        record(store, weekly: 30, hasNoResets: true)

        XCTAssertNil(plan(store)?.plannedReset)
        XCTAssertEqual(resetItems(store), [[weeklyReset], []])
        XCTAssertEqual(try XCTUnwrap(anchors(store).first).value, 63.81, accuracy: 0.005)
        XCTAssertEqual(anchors(store).count, 1)
    }

    func testAnExpiredResetKeepsItsLineAfterARelaunch() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-25T07:20:00Z"))
        record(store, weekly: 80, resets: [weeklyReset])
        clock.set(utc("2026-12-25T08:05:00Z"))
        record(store, weekly: 90, resets: [])

        let line = try XCTUnwrap(plan(store)?.line)
        XCTAssertEqual(line.value(at: utc("2026-12-25T07:29:00Z")), 100)
        XCTAssertEqual(line.value(at: utc("2026-12-25T07:58:00Z")), 100)
        XCTAssertEqual(line.value(at: clock.now), 45.29, accuracy: 0.005)
        XCTAssertEqual(anchors(store).map(\.used), [80, 80, 80, 90])
        let relaunched = await makeStore()
        XCTAssertEqual(plan(relaunched)?.line, line)
    }

    func testARelaunchRightAfterAnOutsideResetKeepsTheRestartedLine() async throws {
        let store = await makeStore()
        record(store, weekly: 80, resets: [weeklyReset])
        advance(minutes: 5)
        record(store, weekly: 1, resets: [])
        XCTAssertEqual(try XCTUnwrap(plan(store)).pace, 0, accuracy: 0.001)

        let relaunched = await makeStore()
        XCTAssertEqual(plan(relaunched), plan(store))
        advance(minutes: 5)
        XCTAssertEqual(try XCTUnwrap(plan(relaunched)).pace, 0.07, accuracy: 0.01)
    }

    func testARelaunchAfterAnAnchorWithoutAPointKeepsTheLineInOrder() async throws {
        let store = await makeStore()
        record(store, weekly: 19, resets: [])
        advance(minutes: 5)
        record(store, weekly: 20, resets: [])
        advance(minutes: 5)
        record(store, weekly: 20, resets: [weeklyReset])
        XCTAssertEqual(points(store, "weekly").count, 2)
        XCTAssertEqual(anchors(store).map(\.at), [clock.now])

        let relaunched = await makeStore()
        XCTAssertEqual(plan(relaunched), plan(store))
        let times = try XCTUnwrap(plan(relaunched)).line.points.map(\.time)
        XCTAssertEqual(times, times.sorted())
    }

    func testAResetFirstSeenAfterItsTargetIsPlannedFromNow() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-26T10:00:00Z"))
        record(store, weekly: 40, fable: 50, resets: [lateReset])

        XCTAssertEqual(anchors(store).map(\.resource), ["fable", "weekly"])
        XCTAssertEqual(anchors(store).map(\.used), [50, 40])
        for resource in ["weekly", "fable"] {
            let point = try XCTUnwrap(points(store, resource).last)
            XCTAssertEqual(try XCTUnwrap(point.pace), 60.714, accuracy: 0.001)
            XCTAssertEqual(point.pace, point.plain)
        }
        XCTAssertEqual(plan(store)?.plannedReset?.target, utc("2026-12-26T21:00:00Z"))

        advance(minutes: 5)
        record(store, weekly: 40, fable: 50, resets: [lateReset])
        XCTAssertEqual(anchors(store).count, 2)
    }

    func testAResetFirstSeenAfterItsTargetInANewWindowIsPlannedFromNow() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-21T10:00:00Z"))
        let march = RateLimitReset(id: "march#1", expiresAt: utc("2027-03-09T07:59:00Z"), type: .weekly)
        record(store, weekly: 60, fable: 70, resetsAt: windowStart, resets: [march])
        XCTAssertEqual(anchors(store), [])
        clock.set(utc("2026-12-26T10:00:00Z"))
        record(store, weekly: 40, fable: 50, resets: [lateReset, march])

        XCTAssertEqual(anchors(store).map(\.resource), ["fable", "weekly"])
        let point = try XCTUnwrap(points(store, "weekly").last)
        XCTAssertEqual(try XCTUnwrap(point.pace), 60.714, accuracy: 0.001)
        XCTAssertEqual(plan(store)?.plannedReset?.target, utc("2026-12-26T21:00:00Z"))
        XCTAssertNil(try dueAlert(store))
    }

    func testAWeeklyResetFirstSeenAfterItsTargetIsNotMissedWhenOnlyTheWeeklyWindowIsNew() async throws {
        let store = await makeStore()
        let fableEnd = utc("2026-12-24T10:00:00Z")
        clock.set(utc("2026-12-21T10:00:00Z"))
        record(store, weekly: 60, fable: 30, resetsAt: windowStart, fableResetsAt: fableEnd, hasNoResets: true)
        clock.set(utc("2026-12-23T20:40:00Z"))
        let reset = RateLimitReset(id: "new#1", expiresAt: utc("2026-12-23T21:00:00Z"), type: .weekly)
        record(store, weekly: 10, fable: 40, fableResetsAt: fableEnd, resets: [reset])

        try assertPlannedFromNow(store, "weekly", other: "fable")
    }

    func testAFableResetFirstSeenAfterItsTargetIsNotMissedWhenOnlyTheFableWindowIsNew() async throws {
        let store = await makeStore()
        let weeklyEnd = utc("2026-12-24T10:00:00Z")
        clock.set(utc("2026-12-21T10:00:00Z"))
        record(store, weekly: 30, fable: 60, resetsAt: weeklyEnd, fableResetsAt: windowStart, hasNoResets: true)
        clock.set(utc("2026-12-23T20:40:00Z"))
        let reset = RateLimitReset(id: "new#1", expiresAt: utc("2026-12-23T21:00:00Z"), type: .fable)
        let fableEnd = utc("2026-12-29T04:00:00Z")
        record(store, weekly: 40, fable: 10, resetsAt: weeklyEnd, fableResetsAt: fableEnd, resets: [reset])

        try assertPlannedFromNow(store, "fable", other: "weekly")
    }

    func testAHeldResetWhoseTypeBecomesKnownInANewWindowIsPlannedFromNow() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-21T10:00:00Z"))
        let untyped = RateLimitReset(id: lateReset.id, expiresAt: lateReset.expiresAt, type: .unknown)
        record(store, weekly: 60, resetsAt: windowStart, resets: [untyped])
        clock.set(utc("2026-12-26T10:00:00Z"))
        record(store, weekly: 40, resets: [lateReset])

        XCTAssertEqual(anchors(store).map(\.resource), ["weekly"])
        XCTAssertEqual(try XCTUnwrap(points(store, "weekly").last?.pace), 60.714, accuracy: 0.001)
        XCTAssertEqual(plan(store)?.plannedReset?.target, utc("2026-12-26T21:00:00Z"))
        XCTAssertNil(try dueAlert(store))
    }

    func testAHeldResetMissedInANewWindowKeepsTheHold() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-21T10:00:00Z"))
        record(store, weekly: 60, resetsAt: windowStart, resets: [lateReset])
        clock.set(utc("2026-12-26T10:00:00Z"))
        record(store, weekly: 40, resets: [lateReset])

        XCTAssertEqual(anchors(store), [])
        XCTAssertEqual(points(store, "weekly").last?.pace, 100)
        XCTAssertEqual(plan(store)?.plannedReset?.target, utc("2026-12-25T16:00:00Z"))
    }

    func testAMissedResetThatReplacesAnotherInTheSameWindowKeepsThePaceValue() async throws {
        let store = await makeStore()
        clock.set(utc("2026-12-25T10:00:00Z"))
        record(store, weekly: 40, resets: [lateReset])
        let oldPace = try XCTUnwrap(points(store, "weekly").last?.pace)
        advance(minutes: 5)
        record(store, weekly: 41, resets: [.init(id: "new#1", expiresAt: utc("2026-12-25T10:30:00Z"), type: .weekly)])

        XCTAssertGreaterThan(oldPace, 90)
        XCTAssertEqual(try XCTUnwrap(anchors(store).last).value, oldPace, accuracy: 0.2)
    }

    func testImportedPointsDoNotMakeAnOldResetLookNew() async {
        let store = await makeStore()
        record(store, weekly: 20)
        advance(minutes: 5)
        record(store, weekly: 21, resets: [weeklyReset])

        XCTAssertEqual(anchors(store), [])
    }

    func testAResetKeptForWeeksStaysInMemory() async {
        let store = await makeStore()
        let march = RateLimitReset(id: "march#1", expiresAt: utc("2027-03-09T07:59:00Z"), type: .weekly)
        for day in 0..<45 {
            let windowsAhead = (day + 2) / 7
            let resetsAt = utc("2026-12-29T04:00:00Z").addingTimeInterval(Double(windowsAhead) * 7 * 86_400)
            record(store, weekly: 20, resetsAt: resetsAt, resets: [march])
            advance(minutes: 24 * 60)
        }

        XCTAssertEqual(anchors(store), [])
        let kept = store.records.compactMap { record -> [RateLimitReset]? in
            if case .resets(let resets) = record { resets.items } else { nil }
        }
        XCTAssertFalse(kept.isEmpty)
        XCTAssertEqual(Set(kept), [[march]])
    }

    func testAClaimKeepsTheOldPlanUntilTheMeterShowsIt() async throws {
        let store = await makeStore()
        record(store, weekly: 90, fable: 95, resets: [weeklyReset])
        advance(minutes: 1)
        store.recordResetUsed(cardID: "claude", .init(itemID: "g#1", resources: ["weekly", "fable"], sentAt: clock.now))
        advance(minutes: 1)
        record(store, weekly: 91, fable: 95, resets: [])
        XCTAssertEqual(anchors(store), [])
        XCTAssertEqual(plan(store)?.plannedReset?.itemID, "g#1")

        advance(minutes: 3)
        record(store, weekly: 1, fable: 0, resets: [])
        let weekly = anchors(store).filter { $0.resource == "weekly" }
        XCTAssertEqual(weekly.map(\.at), [utc("2026-12-24T04:01:00Z"), utc("2026-12-24T04:01:00Z")])
        XCTAssertEqual(weekly.map(\.used), [90, 0])
        XCTAssertEqual(weekly[0].value, 63.61, accuracy: 0.01)
        XCTAssertEqual(weekly[1].value, 0)
        XCTAssertNil(plan(store)?.plannedReset)
        XCTAssertEqual(try XCTUnwrap(points(store, "weekly").last?.pace), 0.056, accuracy: 0.01)

        advance(minutes: 5)
        record(store, weekly: 2, fable: 0, resets: [])
        XCTAssertEqual(anchors(store).count, 4)
        let relaunched = await makeStore()
        XCTAssertEqual(relaunched.records, store.records)
        XCTAssertEqual(plan(relaunched), plan(store))
    }

    func testAClaimFollowedByALongPauseStillRestartsTheLine() async {
        let store = await makeStore()
        record(store, weekly: 40, resets: [weeklyReset])
        advance(minutes: 1)
        store.recordResetUsed(cardID: "claude", .init(itemID: "g#1", resources: ["weekly"], sentAt: clock.now))
        let used = clock.now
        advance(minutes: 24 * 60)
        record(store, weekly: 45, resets: [])

        XCTAssertEqual(plan(store)?.anchor, .init(time: used, value: 0, used: 0))
    }

    func testAFableOnlyResetAnchorsTheWeeklyLineAtItsRealUsage() async {
        let fable = RateLimitReset(id: "f#1", expiresAt: utc("2026-12-28T21:00:00Z"), type: .fable)
        for (item, isKnown) in [(fable, true), (.init(id: "f#1", expiresAt: fable.expiresAt, type: .unknown), false)] {
            directory = directory.appendingPathComponent("\(isKnown)", isDirectory: true)
            let store = await makeStore()
            record(store, weekly: 50, fable: 80, resets: [item])
            advance(minutes: 5)
            record(store, weekly: 10, fable: 0, resets: [])

            XCTAssertEqual(anchors(store).last { $0.resource == "weekly" }?.value, 10)
            XCTAssertEqual(anchors(store).last { $0.resource == "fable" }?.value, 0)
        }
    }

    func testAnUnusedCodexWindowPlansNothing() async throws {
        let store = await makeStore()
        let credit = RateLimitReset(id: "credit", expiresAt: utc("2026-12-29T12:00:00Z"), type: .codexCredit)
        for _ in 0..<3 {
            record(store, card: "codex", weekly: 0, resetsAt: clock.now.addingTimeInterval(7 * 86_400), resets: [credit])
            XCTAssertNil(plan(store, card: "codex"))
            advance(minutes: 5)
        }
        XCTAssertEqual(try XCTUnwrap(points(store, "weekly").last?.pace), 0, accuracy: 0.001)

        record(store, card: "codex", weekly: 1, resetsAt: clock.now.addingTimeInterval(7 * 86_400 - 120), resets: [credit])
        XCTAssertEqual(plan(store, card: "codex")?.plannedReset?.itemID, "credit")
        XCTAssertEqual(anchors(store), [])
    }

    func testACodexClaimKeepsTheOldPlanUntilTheWindowChanges() async throws {
        let store = await makeStore()
        recordClaimedCredit(store)
        XCTAssertEqual(anchors(store), [])
        XCTAssertEqual(plan(store, card: "codex")?.plannedReset?.itemID, "credit")
        let relaunched = await makeStore()
        XCTAssertEqual(plan(relaunched, card: "codex"), plan(store, card: "codex"))

        let newEnd = clock.now.addingTimeInterval(7 * 86_400 - 90)
        advance(minutes: 4)
        record(store, card: "codex", weekly: 1, resetsAt: newEnd, resets: [])
        XCTAssertEqual(anchors(store), [])
        XCTAssertNil(plan(store, card: "codex")?.plannedReset)
        XCTAssertEqual(try XCTUnwrap(plan(store, card: "codex")).pace, 0.05, accuracy: 0.05)

        advance(minutes: 5)
        record(store, card: "codex", weekly: 2, resetsAt: newEnd, resets: [
            .init(id: "new", expiresAt: newEnd.addingTimeInterval(-2 * 86_400), type: .codexCredit)
        ])
        XCTAssertEqual(anchors(store).map(\.at), [clock.now], "a credit that appears in the new window is news")
    }

    func testACodexClaimThatChangesNothingEndsThePlanAfterTenMinutes() async throws {
        let store = await makeStore()
        recordClaimedCredit(store)
        let oldPace = try XCTUnwrap(points(store, "weekly").last?.pace)
        for _ in 0..<2 {
            advance(minutes: 9)
            record(store, card: "codex", weekly: 91, resetsAt: codexWindowEnd, resets: [])
        }

        XCTAssertNil(plan(store, card: "codex")?.plannedReset)
        XCTAssertEqual(anchors(store).count, 1)
        XCTAssertEqual(try XCTUnwrap(anchors(store).first).value, oldPace, accuracy: 0.3)
    }

    func testThePlanIsUnknownUntilTheHistoryIsLoaded() async {
        let store = UsageHistoryStore(directory: directory, now: { [clock] in clock!.now })
        XCTAssertNil(store.paceInputs)
        record(store, weekly: 30, resets: [weeklyReset])
        XCTAssertNil(store.paceInputs)
        await store.load()
        XCTAssertEqual(store.paceInputs?.keys.sorted(), ["claude"])
    }

    func testTheRowReadsThePlanOfItsCard() async throws {
        let store = await makeStore()
        record(store, weekly: 30, resets: [weeklyReset])
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        let suite = "UsageHistoryPaceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dataStore = WidgetDataStore(
            registry: WidgetRegistry(providers: [provider], descriptors: ResetCardFixture.descriptors),
            providers: [], cache: ProviderSnapshotCache(userDefaults: defaults, storageKey: "k", ttl: 9_999),
            defaults: defaults
        )
        dataStore.paceInput = { store.paceInputs?[$0] }
        dataStore.snapshots["claude"] = ResetCardFixture.snapshot(weekly: 30)

        let row = dataStore.data(for: ResetCardFixture.descriptors[0])
        XCTAssertEqual(row.plannedPace?.plan(at: clock.now)?.plannedReset?.itemID, "g#1")
    }

    // MARK: - Helpers

    private func makeStore() async -> UsageHistoryStore {
        let store = UsageHistoryStore(
            directory: directory, now: { [clock] in clock!.now }, calendar: { PacePlannerFixture.paris }
        )
        await store.load()
        return store
    }

    private func advance(minutes: Double) {
        clock.set(clock.now.addingTimeInterval(minutes * 60))
    }

    private func record(
        _ store: UsageHistoryStore, card: String = "claude", weekly: Double, fable: Double? = nil,
        resetsAt: Date? = nil, fableResetsAt: Date? = nil, resets: [RateLimitReset]? = nil, hasNoResets: Bool = false
    ) {
        var snapshot = ResetCardFixture.snapshot(
            card: card, weekly: weekly, fable: fable, resetsAt: resetsAt, fableResetsAt: fableResetsAt, resets: resets
        )
        snapshot.hasNoResets = hasNoResets
        store.record(snapshot, descriptors: ResetCardFixture.descriptors)
    }

    private func assertPlannedFromNow(
        _ store: UsageHistoryStore, _ resource: String, other: String, line: UInt = #line
    ) throws {
        XCTAssertEqual(anchors(store).map(\.resource), [resource], line: line)
        XCTAssertEqual(try XCTUnwrap(anchors(store).first).value, 24.206, accuracy: 0.001, line: line)
        XCTAssertEqual(try XCTUnwrap(points(store, resource).last?.pace), 24.206, accuracy: 0.001, line: line)
        let otherPoint = try XCTUnwrap(points(store, other).last)
        XCTAssertEqual(otherPoint.pace, otherPoint.plain, line: line)
        XCTAssertNil(try dueAlert(store), line: line)
    }

    private func dueAlert(_ store: UsageHistoryStore) throws -> ResetAlert? {
        let input = try XCTUnwrap(store.paceInputs?["claude"])
        let card = ResetAlert.Card(cardID: "claude", input: input, history: store.records)
        return ResetAlert.due(for: card, delivered: [], now: clock.now)
    }

    private let codexWindowEnd = utc("2026-12-27T13:49:28Z")

    /// The refresh right after a claim: the credit is gone, but the old window is still reported.
    private func recordClaimedCredit(_ store: UsageHistoryStore) {
        let credit = RateLimitReset(id: "credit", expiresAt: utc("2026-12-26T06:14:08Z"), type: .codexCredit)
        record(store, card: "codex", weekly: 90, resetsAt: codexWindowEnd, resets: [credit])
        advance(minutes: 1)
        store.recordResetUsed(cardID: "codex", .init(itemID: "credit", resources: ["weekly"], sentAt: clock.now))
        advance(minutes: 1)
        record(store, card: "codex", weekly: 91, resetsAt: codexWindowEnd, resets: [])
    }

    private func resetItems(_ store: UsageHistoryStore) -> [[RateLimitReset]] {
        store.records.compactMap { if case .resets(let resets) = $0 { resets.items } else { nil } }
    }

    private func plan(_ store: UsageHistoryStore, card: String = "claude") -> PacePlanner.LimitPlan? {
        guard var input = store.paceInputs?[card] else { return nil }
        input.now = clock.now
        return PacePlanner.plan(input)[.weekly]
    }

    private func points(_ store: UsageHistoryStore, _ resource: String) -> [UsageHistoryRecord.Point] {
        store.records.compactMap { if case .point(let point) = $0, point.resource == resource { point } else { nil } }
    }

    private func anchors(_ store: UsageHistoryStore) -> [UsageHistoryRecord.Anchor] {
        store.records.compactMap { if case .anchor(let anchor) = $0 { anchor } else { nil } }
    }

    private func lines(_ file: String) throws -> [String] {
        try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }
}
