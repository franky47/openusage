import XCTest
@testable import OpenUsage

@MainActor
final class UsageHistoryStoreTests: XCTestCase {
    private nonisolated static let start = OpenUsageISO8601.date(from: "2026-12-24T04:00:00Z")!
    private static let week: TimeInterval = 7 * 86_400
    private static let descriptors: [WidgetDescriptor] = {
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        return [
            .percent(id: "weekly", provider: provider, title: "Weekly", metricLabel: "Weekly")
                .exportingLimit("weekly", unit: "percent"),
            .percent(id: "fable", provider: provider, title: "Fable", metricLabel: "Fable")
                .exportingLimit("fable", unit: "percent"),
            .values(
                id: "resets", provider: provider, title: "Resets", metricLabel: "Resets", traySuffix: "resets",
                showsResetExpiries: true
            ).exportingLimit("rateLimitResets", kind: .balance, unit: "resets", source: .value(kind: .count))
        ]
    }()

    private var directory: URL!
    private var clock: TestClock!
    private var windowEnd: Date { Self.start.addingTimeInterval(5 * 86_400) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageHistoryStoreTests.\(UUID().uuidString)", isDirectory: true)
        clock = TestClock(Self.start)
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Points

    func testAPointIsOneJSONLineInItsMonthFile() async throws {
        let store = await makeStore()
        record(store, weekly: 30)

        let line = try XCTUnwrap(try lines("2026-12.jsonl").first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(object["kind"] as? String, "point")
        XCTAssertEqual(object["at"] as? String, "2026-12-24T04:00:00Z")
        XCTAssertEqual(object["cardId"] as? String, "claude")
        XCTAssertEqual(object["resource"] as? String, "weekly")
        XCTAssertEqual(object["used"] as? Double, 30)
        XCTAssertEqual(object["limit"] as? Double, 100)
        XCTAssertEqual(object["resetsAt"] as? String, "2026-12-29T04:00:00Z")
        XCTAssertEqual(object["windowSeconds"] as? Double, 604_800)
        XCTAssertEqual(try XCTUnwrap(object["plain"] as? Double), 200.0 / 7, accuracy: 0.001)
        XCTAssertEqual(object["pace"] as? Double, object["plain"] as? Double)
    }

    func testAnUnchangedReadingIsWrittenAgainOnlyAfterThirtyMinutes() async {
        let store = await makeStore()
        record(store, weekly: 30)
        advance(minutes: 5)
        record(store, weekly: 30, resetsAt: windowEnd.addingTimeInterval(-1))
        XCTAssertEqual(points(store).count, 1)
        advance(minutes: 25)
        record(store, weekly: 30)
        XCTAssertEqual(points(store).count, 2)
    }

    func testAReadingOfSomeLimitsKeepsThePlanOfTheOthers() async {
        let store = await makeStore()
        record(store, weekly: 30, fable: 20)
        advance(minutes: 5)
        var fableOnly = snapshot(weekly: 0, fable: 25)
        fableOnly.lines.removeAll { $0.label == "Weekly" }
        fableOnly.limitsObservedAt = clock.now.addingTimeInterval(-60)

        store.record(fableOnly, descriptors: Self.descriptors, keepingOtherLimits: true)

        XCTAssertNotNil(store.paceInputs?["claude"]?.limits[.weekly], "the weekly plan stays")
        XCTAssertEqual(points(store).map(\.resource), ["weekly", "fable", "fable"], "only the read limit is written")
        XCTAssertEqual(points(store).last?.at, clock.now.addingTimeInterval(-60))
    }

    func testAChangeInUsedWindowOrWholePacePercentIsWritten() async {
        let store = await makeStore()
        record(store, weekly: 30)
        advance(minutes: 1)
        record(store, weekly: 31)
        advance(minutes: 1)
        record(store, weekly: 31, resetsAt: windowEnd.addingTimeInterval(120))
        XCTAssertEqual(points(store).count, 3)

        let session = Self.start.addingTimeInterval(3 * 3_600)
        record(store, weekly: 31, resetsAt: session, window: 5 * 3_600)
        advance(minutes: 5)
        record(store, weekly: 31, resetsAt: session, window: 5 * 3_600)
        XCTAssertEqual(points(store).count, 5)
    }

    func testAnUnusedWindowThatMovesWithEachRefreshIsNotAChange() async {
        let store = await makeStore()
        for _ in 0..<7 {
            record(store, card: "codex", weekly: 0, resetsAt: clock.now.addingTimeInterval(Self.week - 5))
            advance(minutes: 5)
        }
        XCTAssertEqual(points(store).map(\.at), [0, 30].map { Self.start.addingTimeInterval($0 * 60) })
        record(store, card: "codex", weekly: 0, resetsAt: clock.now.addingTimeInterval(Self.week - 600))
        XCTAssertEqual(points(store).count, 3, "the window started, so its reset time is news")
    }

    func testAHeldSnapshotIsNotRecorded() async {
        let store = await makeStore()
        var held = snapshot(weekly: 30)
        held.limitsAreHeld = true
        store.record(held, descriptors: Self.descriptors)
        XCTAssertEqual(store.records, [])
    }

    func testALimitWithoutAWindowHasNoPace() async {
        let store = await makeStore()
        store.record(
            ProviderSnapshot(providerID: "claude", displayName: "Claude", lines: [
                .progress(label: "Weekly", used: 4, limit: 50, format: .dollars),
                .values(label: "Fable", values: [MetricValue(number: 3, kind: .dollars)])
            ]),
            descriptors: Self.descriptors
        )
        XCTAssertEqual(points(store).map(\.used), [4])
        XCTAssertNil(points(store).first?.plain)
    }

    func testOnlyASuccessfulFetchReachesTheHistory() async {
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        let suite = "UsageHistoryStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = SequenceProviderRuntime(provider: provider, descriptors: Self.descriptors, snapshots: [
            snapshot(weekly: 30), .error(provider: provider, message: "offline"), snapshot(weekly: 40)
        ])
        let store = WidgetDataStore(
            registry: WidgetRegistry(providers: [provider], descriptors: Self.descriptors),
            providers: [runtime],
            cache: ProviderSnapshotCache(userDefaults: defaults, storageKey: "k", ttl: 9_999),
            defaults: defaults
        )
        var fetched: [ProviderSnapshot] = []
        store.onLimitsFetched = { fetched.append($0) }
        for force in [false, false, true, true] { await store.refresh(providerID: "claude", force: force) }
        XCTAssertEqual(fetched.map { $0.line(label: "Weekly") }, [30, 40].map { snapshot(weekly: $0).line(label: "Weekly") })
    }

    // MARK: - Resets

    func testResetItemsAreWrittenOnlyWhenTheyChange() async {
        let store = await makeStore()
        let first = reset("g#1"), second = reset("g#2")
        record(store, weekly: 30, resets: [first, second])
        record(store, weekly: 30, resets: [first, second])
        record(store, weekly: 30, resetCount: 2, resets: [])
        XCTAssertEqual(resetItems(store), [[first, second]], "a count without a list is not a change")
        record(store, weekly: 30, resets: [second])
        record(store, weekly: 30, resets: [])
        XCTAssertEqual(resetItems(store), [[first, second], [second], []])
    }

    func testAClaimIsRecordedOnceEvenWhenTheMeterLags() async {
        let store = await makeStore()
        record(store, weekly: 90, fable: 95)
        advance(minutes: 1)
        claim(store, "g#1")
        record(store, weekly: 91, fable: 95)
        advance(minutes: 3)
        record(store, weekly: 0, fable: 0)
        XCTAssertEqual(uses(store), [.init(
            at: Self.start.addingTimeInterval(60), cardID: "claude", itemID: "g#1", resources: ["weekly", "fable"]
        )])
    }

    func testAClaimThatNamesNoLimitTakesTheLimitsThatDropAfterIt() async {
        let store = await makeStore()
        record(store, weekly: 40, fable: 100)
        advance(minutes: 1)
        claim(store, "fable-grant#1", resources: [])
        XCTAssertEqual(uses(store).map(\.resources), [[]])
        advance(minutes: 1)
        record(store, weekly: 40, fable: 100)
        advance(minutes: 2)
        record(store, weekly: 28, fable: 0)
        advance(minutes: 1)
        record(store, weekly: 28, fable: 0)

        let expected = UsageHistoryRecord.ResetUsed(
            at: Self.start.addingTimeInterval(60), cardID: "claude", itemID: "fable-grant#1",
            resources: ["weekly", "fable"]
        )
        XCTAssertEqual(uses(store), [expected])
        let relaunched = await makeStore()
        XCTAssertEqual(uses(relaunched), [expected])
        XCTAssertEqual(relaunched.records, store.records)
    }

    func testAClaimThatDidNotClearWeeklyRecordsEveryLimitThatDrops() async {
        let store = await makeStore()
        record(store, weekly: 40, fable: 60)
        advance(minutes: 1)
        claim(store, "g#1", resources: ClaudeProvider.weeklyResources(cleared: ["seven_day_overage_included"]))
        advance(minutes: 1)
        record(store, weekly: 10, fable: 0)
        XCTAssertEqual(uses(store).map(\.itemID), ["g#1"])
        XCTAssertEqual(uses(store).map(\.resources), [["weekly", "fable"]])
    }

    func testAnOldClaimThatNamesNoLimitDoesNotTakeALaterDrop() async {
        let store = await makeStore()
        record(store, weekly: 0, fable: 0)
        claim(store, "g#1", resources: [])
        advance(minutes: 24 * 60)
        record(store, weekly: 50, fable: 60)
        advance(minutes: 30)
        record(store, weekly: 0, fable: 0)
        XCTAssertEqual(uses(store).map(\.itemID), ["g#1", nil])
        XCTAssertEqual(uses(store).map(\.resources), [[], ["weekly", "fable"]])
    }

    func testAClaimReportedAfterItsDropCompletesTheDetectedUse() async {
        let store = await makeStore()
        record(store, weekly: 90, fable: 95)
        advance(minutes: 1)
        let sentAt = clock.now
        advance(minutes: 4)
        record(store, weekly: 0, fable: 0)
        let detectedAt = clock.now
        advance(minutes: 30)
        claim(store, "g#1", resources: [], sentAt: sentAt)
        claim(store, "g#1", resources: [], sentAt: sentAt)

        let expected = UsageHistoryRecord.ResetUsed(
            at: detectedAt, cardID: "claude", itemID: "g#1", resources: ["weekly", "fable"]
        )
        XCTAssertEqual(uses(store), [expected])
        let relaunched = await makeStore()
        XCTAssertEqual(uses(relaunched), [expected])
    }

    func testAClaimSentAfterAnOutsideUseIsItsOwnUse() async {
        let store = await makeStore()
        record(store, weekly: 90)
        advance(minutes: 5)
        record(store, weekly: 0)
        advance(minutes: 5)
        claim(store, "g#1")
        advance(minutes: 5)
        claim(store, "g#2")
        XCTAssertEqual(uses(store).map(\.itemID), [nil, "g#1", "g#2"])
    }

    func testAPointFromBeforeAClaimIsNotASecondUse() async {
        for lateBeforeFresh in [true, false] {
            let claude = await makeStore()
            record(claude, weekly: 90)
            advance(minutes: 5)
            claim(claude, "g#1", resources: ["weekly"])
            for used in lateBeforeFresh ? [91.0, 0, 1] : [0, 91, 1] {
                advance(minutes: 1)
                record(claude, weekly: used)
            }
            XCTAssertEqual(uses(claude).map(\.itemID), ["g#1"])

            let codex = await makeStore()
            let oldEnd = windowEnd
            record(codex, card: "codex", weekly: 90, resetsAt: oldEnd)
            advance(minutes: 5)
            claim(codex, card: "codex", "credit", resources: ["weekly"])
            let newEnd = clock.now.addingTimeInterval(Self.week)
            for (used, end) in lateBeforeFresh ? [(91.0, oldEnd), (1, newEnd), (2, newEnd)] : [(1, newEnd), (91, oldEnd), (2, newEnd)] {
                advance(minutes: 1)
                record(codex, card: "codex", weekly: used, resetsAt: end)
            }
            XCTAssertEqual(uses(codex).filter { $0.cardID == "codex" }.map(\.itemID), ["credit"])
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAClaudeDropInsideTheWindowIsAResetUsedElsewhere() async {
        let cases: [(before: (Double, Double), after: (Double, Double), uses: [[String]])] = [
            ((40, 60), (21, 40), [["weekly", "fable"]]),
            ((100, 12), (0, 0), [["weekly", "fable"]]),
            ((100, 12), (0, 12), [["weekly"]]),
            ((40, 60), (21, 41), [])
        ]
        for (before, after, expected) in cases {
            let store = await makeStore()
            record(store, weekly: before.0, fable: before.1)
            advance(minutes: 40)
            record(store, weekly: after.0, fable: after.1)
            XCTAssertEqual(uses(store).map(\.resources), expected, "\(before) to \(after)")
            XCTAssertEqual(uses(store).compactMap(\.itemID), [])
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testTheEndOfAClaudeWindowIsNotAReset() async {
        let store = await makeStore()
        record(store, weekly: 90)
        clock.set(windowEnd.addingTimeInterval(300))
        record(store, weekly: 0, resetsAt: windowEnd.addingTimeInterval(Self.week))
        XCTAssertEqual(uses(store), [])
    }

    func testAnEarlyCodexWindowIsAResetUsedElsewhere() async {
        let store = await makeStore()
        record(store, card: "codex@ab12cd34", weekly: 96)
        advance(minutes: 30)
        record(store, card: "codex@ab12cd34", weekly: 0, resetsAt: clock.now.addingTimeInterval(Self.week - 60))
        XCTAssertEqual(uses(store).map(\.resources), [["weekly"]])
    }

    func testACodexResetJustBeforeTheWindowEndsIsAResetUsedElsewhere() async {
        let store = await makeStore()
        let oldEnd = clock.now.addingTimeInterval(15 * 60)
        record(store, card: "codex", weekly: 96, resetsAt: oldEnd)
        let usedAt = clock.now.addingTimeInterval(10 * 60)
        advance(minutes: 17)
        record(store, card: "codex", weekly: 1, resetsAt: usedAt.addingTimeInterval(Self.week))
        XCTAssertEqual(uses(store).map(\.resources), [["weekly"]])
    }

    func testACodexResetTheMeterShowsLateIsAResetUsedElsewhere() async {
        let store = await makeStore()
        let usedAt = clock.now
        advance(minutes: 4)
        record(store, card: "codex", weekly: 72)
        advance(minutes: 5)
        record(store, card: "codex", weekly: 1, resetsAt: usedAt.addingTimeInterval(Self.week))
        XCTAssertEqual(uses(store).map(\.resources), [["weekly"]])
    }

    func testTheNextCodexWindowIsNotAReset() async {
        for startsAfterEnd in [-1.0, 0, 60] {
            let store = await makeStore()
            let oldEnd = clock.now.addingTimeInterval(15 * 60)
            record(store, card: "codex", weekly: 96, resetsAt: oldEnd)
            advance(minutes: 17)
            record(
                store, card: "codex", weekly: 1, resetsAt: oldEnd.addingTimeInterval(startsAfterEnd + Self.week)
            )
            XCTAssertEqual(uses(store), [])
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAnUnusedOrOlderCodexWindowIsNotAReset() async {
        let store = await makeStore()
        record(store, card: "codex", weekly: 0, resetsAt: clock.now.addingTimeInterval(Self.week))
        advance(minutes: 30)
        record(store, card: "codex", weekly: 0, resetsAt: clock.now.addingTimeInterval(Self.week))
        record(store, card: "codex", weekly: 12, resetsAt: clock.now.addingTimeInterval(Self.week))
        advance(minutes: 30)
        record(store, card: "codex", weekly: 5, resetsAt: clock.now.addingTimeInterval(Self.week - 86_400))
        XCTAssertEqual(uses(store), [])
    }

    // MARK: - Files

    func testOnlyTheReleaseAppUsesTheRealHistoryFolder() {
        func folder(_ bundleIdentifier: String?) -> String {
            UsageHistoryFiles.defaultDirectory(bundleIdentifier: bundleIdentifier).lastPathComponent
        }
        XCTAssertEqual(folder("com.robinebers.openusage"), "history")
        XCTAssertEqual(folder("com.robinebers.openusage.dev"), "history-dev")
        XCTAssertEqual(folder(nil), "history-dev")
    }

    func testRecordsSurviveARelaunch() async {
        let store = await makeStore()
        claim(store, "g#1")
        record(store, weekly: 30, resets: [reset("g#2")])
        let relaunched = await makeStore()
        XCTAssertEqual(relaunched.records, store.records)
        XCTAssertEqual(relaunched.records.count, 3)
    }

    func testWritesBeforeTheLoadWaitForIt() async throws {
        let earlier = await makeStore()
        record(earlier, weekly: 30)

        let store = UsageHistoryStore(directory: directory, now: { [clock] in clock!.now })
        advance(minutes: 5)
        record(store, weekly: 30)
        record(store, weekly: 31)
        XCTAssertEqual(store.records, [])
        await store.load()
        XCTAssertEqual(points(store).map(\.used), [30, 31])
        XCTAssertEqual(try lines("2026-12.jsonl").count, 2)
    }

    func testMemoryKeepsThirtyFiveDaysAndFilesKeepEverything() async throws {
        let store = await makeStore()
        record(store, weekly: 30)
        clock.set(Self.start.addingTimeInterval(36 * 86_400))
        record(store, weekly: 40)
        XCTAssertEqual(points(store).map(\.used), [40])
        XCTAssertEqual(try lines("2026-12.jsonl").count, 1)
        XCTAssertEqual(try lines("2027-01.jsonl").count, 1)
        let relaunched = await makeStore()
        XCTAssertEqual(points(relaunched).map(\.used), [40])
    }

    func testACutOffLineCostsOnlyItself() async throws {
        let store = await makeStore()
        record(store, weekly: 30)
        let file = directory.appendingPathComponent("2026-12.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"kind":"poi"#.utf8))
        try handle.close()

        record(store, weekly: 31)
        let relaunched = await makeStore()
        XCTAssertEqual(points(relaunched).map(\.used), [30, 31])
    }

    func testAFailedWriteKeepsTheAppRunning() async throws {
        try Data().write(to: directory)
        let store = await makeStore()
        record(store, weekly: 30)
        XCTAssertEqual(points(store).map(\.used), [30])
    }

    func testImportedPointsStopAtTheFirstPointOfTheApp() async throws {
        let store = await makeStore()
        advance(minutes: 60)
        record(store, weekly: 30)
        try importLog("""
        2026-12-24T03:30:00Z claude/weekly: 28% used, pace 28% (<1 pts under), resets in 5d 0h at 2026-12-29T04:00:00Z
        2026-12-24T04:00:00Z claude/weekly: 29% used, pace 29% (<1 pts under), resets in 5d 0h at 2026-12-29T04:00:00Z [stale]
        2026-12-24T05:30:00Z claude/weekly: 31% used, pace 29% (2 pts over), resets in 4d 22h at 2026-12-29T04:00:00Z
        2026-12-24T05:30:00Z claude/fable: 7% used, pace 64% (57 pts under), use reset by Fri 08:29, resets in 4d 22h at 2026-12-29T03:59:59Z
        2026-12-24T05:30:00Z copilot/premiumCredits: 2% used, pace 68% (67 pts under), resets in 9d 12h at 2027-01-01T00:00:00Z
        """)
        clock.set(Self.start.addingTimeInterval(86_400))
        let relaunched = await makeStore()
        XCTAssertEqual(points(relaunched).map(\.resource), ["weekly", "weekly", "fable"])
        XCTAssertEqual(points(relaunched).map(\.used), [28, 30, 7])
        let imported = try XCTUnwrap(points(relaunched).first)
        XCTAssertEqual(try XCTUnwrap(imported.plain), (2 - 0.5 / 24) / 7 * 100, accuracy: 0.001)
        XCTAssertEqual(imported.pace, imported.plain)
        XCTAssertEqual(imported.windowSeconds, Self.week)
    }

    // MARK: - Helpers

    private func makeStore() async -> UsageHistoryStore {
        let store = UsageHistoryStore(directory: directory, now: { [clock] in clock!.now })
        await store.load()
        return store
    }

    private func advance(minutes: Double) {
        clock.set(clock.now.addingTimeInterval(minutes * 60))
    }

    private func claim(
        _ store: UsageHistoryStore, card: String = "claude", _ id: String,
        resources: [String] = ["weekly", "fable"], sentAt: Date? = nil
    ) {
        store.recordResetUsed(
            cardID: card, SpentReset(itemID: id, resources: resources, sentAt: sentAt ?? clock.now)
        )
    }

    private func reset(_ id: String) -> RateLimitReset {
        RateLimitReset(id: id, expiresAt: windowEnd, type: .weekly)
    }

    private func snapshot(
        card: String = "claude", weekly: Double, fable: Double? = nil, resetsAt: Date? = nil,
        window: TimeInterval = 604_800, resetCount: Int? = nil, resets: [RateLimitReset]? = nil
    ) -> ProviderSnapshot {
        func line(_ label: String, _ used: Double) -> MetricLine {
            .progress(
                label: label, used: used, limit: 100, format: .percent, resetsAt: resetsAt ?? windowEnd,
                periodDurationMs: Int(window * 1_000)
            )
        }
        var lines = [line("Weekly", weekly)]
        if let fable { lines.append(line("Fable", fable)) }
        if let resets {
            let count = Double(resetCount ?? resets.count)
            lines.append(.values(label: "Resets", values: [MetricValue(number: count, kind: .count)], resets: resets))
        }
        return ProviderSnapshot(providerID: card, displayName: card, lines: lines)
    }

    private func record(
        _ store: UsageHistoryStore, card: String = "claude", weekly: Double, fable: Double? = nil,
        resetsAt: Date? = nil, window: TimeInterval = 604_800, resetCount: Int? = nil, resets: [RateLimitReset]? = nil
    ) {
        store.record(
            snapshot(
                card: card, weekly: weekly, fable: fable, resetsAt: resetsAt, window: window,
                resetCount: resetCount, resets: resets
            ),
            descriptors: Self.descriptors
        )
    }

    private func points(_ store: UsageHistoryStore) -> [UsageHistoryRecord.Point] {
        store.records.compactMap { if case .point(let point) = $0 { point } else { nil } }
    }

    private func resetItems(_ store: UsageHistoryStore) -> [[RateLimitReset]] {
        store.records.compactMap { if case .resets(let resets) = $0 { resets.items } else { nil } }
    }

    private func uses(_ store: UsageHistoryStore) -> [UsageHistoryRecord.ResetUsed] {
        store.records.compactMap { if case .resetUsed(let use) = $0 { use } else { nil } }
    }

    private func lines(_ file: String) throws -> [String] {
        try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    private func importLog(_ text: String) throws {
        let log = directory.appendingPathComponent("usage.log")
        try Data((text + "\n").utf8).write(to: log)
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("script/import_usage_log.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, log.path, directory.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
