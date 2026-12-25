import XCTest
@testable import OpenUsage

@MainActor
final class WidgetDataStorePushedLimitsTests: XCTestCase {
    private let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
    private let lastLiveRead = Date(timeIntervalSince1970: 1_800_000_000)

    private final class SettableRuntime: ProviderRuntime {
        let provider: Provider
        let widgetDescriptors: [WidgetDescriptor]
        var snapshot: ProviderSnapshot

        init(provider: Provider, descriptors: [WidgetDescriptor], snapshot: ProviderSnapshot) {
            self.provider = provider
            self.widgetDescriptors = descriptors
            self.snapshot = snapshot
        }

        func refresh() async -> ProviderSnapshot { snapshot }
    }

    private func weekly(
        _ used: Double, at time: Date, held: Bool = false, resetsAt: Date? = nil
    ) -> ProviderSnapshot {
        var snapshot = ProviderSnapshot(
            providerID: provider.id,
            displayName: provider.displayName,
            lines: [.progress(label: "Weekly", used: used, limit: 100, format: .percent, resetsAt: resetsAt)],
            refreshedAt: time
        )
        snapshot.limitsAreHeld = held
        snapshot.limitsObservedAt = held ? lastLiveRead : nil
        return snapshot
    }

    private func makeStore(_ runtime: SettableRuntime, name: String) -> WidgetDataStore {
        let suiteName = "OpenUsageTests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return WidgetDataStore(
            registry: WidgetRegistry(providers: [provider], descriptors: runtime.widgetDescriptors),
            providers: [runtime],
            cache: ProviderSnapshotCache(userDefaults: defaults, storageKey: "snapshots"),
            defaults: defaults
        )
    }

    private func makeRuntime() -> SettableRuntime {
        let descriptor = WidgetDescriptor(
            id: "claude.weekly",
            providerID: provider.id,
            metricLabel: "Weekly",
            sample: WidgetData(title: "Weekly", icon: provider.icon, kind: .percent, used: 0, limit: 100)
        ).exportingLimit("weekly", unit: "percent")
        return SettableRuntime(provider: provider, descriptors: [descriptor], snapshot: weekly(75, at: lastLiveRead))
    }

    private func push(_ used: Double, at time: Date, resetsAt: Date? = nil) -> LocalLimitsPush.Request {
        .init(cardID: provider.id, source: "test", limits: [
            "weekly": PushedLimit(used: used, limit: 100, resetsAt: resetsAt, observedAt: time)
        ])
    }

    private func shownWeekly(_ store: WidgetDataStore) -> Double? {
        guard case .progress(_, let used, _, _, _, _, _) = store.snapshots[provider.id]?.line(label: "Weekly") else {
            return nil
        }
        return used
    }

    func testPushWithoutASnapshotIsRefused() {
        let store = makeStore(makeRuntime(), name: "push-no-snapshot")

        XCTAssertNil(store.applyPushedLimits(push(85, at: lastLiveRead.addingTimeInterval(60))))
    }

    func testNewerPushIsShown() async {
        let store = makeStore(makeRuntime(), name: "push-newer")
        await store.refresh(providerID: provider.id, force: true)

        let applied = store.applyPushedLimits(push(85, at: lastLiveRead.addingTimeInterval(60)))

        XCTAssertEqual(applied, ["weekly"])
        XCTAssertEqual(shownWeekly(store), 85)
    }

    func testOlderPushIsIgnored() async {
        let store = makeStore(makeRuntime(), name: "push-older")
        await store.refresh(providerID: provider.id, force: true)

        let applied = store.applyPushedLimits(push(70, at: lastLiveRead.addingTimeInterval(-60)))

        XCTAssertEqual(applied, [])
        XCTAssertEqual(shownWeekly(store), 75)
    }

    func testHeldRefreshKeepsTheNewerPush() async {
        let runtime = makeRuntime()
        let store = makeStore(runtime, name: "push-held")
        await store.refresh(providerID: provider.id, force: true)
        _ = store.applyPushedLimits(push(85, at: lastLiveRead.addingTimeInterval(3_600)))

        runtime.snapshot = weekly(75, at: lastLiveRead.addingTimeInterval(7_200), held: true)
        await store.refresh(providerID: provider.id, force: true)

        XCTAssertEqual(shownWeekly(store), 85)
    }

    func testLiveRefreshReplacesAnOlderPush() async {
        let runtime = makeRuntime()
        let store = makeStore(runtime, name: "push-live")
        await store.refresh(providerID: provider.id, force: true)
        _ = store.applyPushedLimits(push(85, at: lastLiveRead.addingTimeInterval(3_600)))

        runtime.snapshot = weekly(90, at: lastLiveRead.addingTimeInterval(7_200))
        await store.refresh(providerID: provider.id, force: true)

        XCTAssertEqual(shownWeekly(store), 90)
    }

    func testAppliedPushReachesTheUsageHistory() async {
        let store = makeStore(makeRuntime(), name: "push-history")
        await store.refresh(providerID: provider.id, force: true)
        var recorded: [ProviderSnapshot] = []
        store.onPushedReading = { recorded.append($0) }

        _ = store.applyPushedLimits(push(85, at: lastLiveRead.addingTimeInterval(60)))
        _ = store.applyPushedLimits(push(80, at: lastLiveRead.addingTimeInterval(30)))

        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.limitsAreHeld, false)
        XCTAssertEqual(recorded.first?.lines.map(\.label), ["Weekly"])
        XCTAssertEqual(recorded.first?.limitsObservedAt, lastLiveRead.addingTimeInterval(60))
    }

    func testPushOnePointLowerThanTheLiveReadingKeepsTheShownValue() async {
        let store = makeStore(makeRuntime(), name: "push-one-point-lower")
        await store.refresh(providerID: provider.id, force: true)
        var recorded: [ProviderSnapshot] = []
        store.onPushedReading = { recorded.append($0) }

        let applied = store.applyPushedLimits(push(74, at: lastLiveRead.addingTimeInterval(60)))

        XCTAssertEqual(applied, ["weekly"])
        XCTAssertEqual(shownWeekly(store), 75)
        XCTAssertEqual(
            recorded.map(\.lines), [[.progress(label: "Weekly", used: 75, limit: 100, format: .percent)]]
        )
        XCTAssertEqual(recorded.map(\.limitsObservedAt), [lastLiveRead.addingTimeInterval(60)])
    }

    func testPushOnePointLowerWithAFloatingPointErrorKeepsTheShownValue() async {
        let runtime = makeRuntime()
        runtime.snapshot = weekly(30, at: lastLiveRead)
        let store = makeStore(runtime, name: "push-float-error")
        await store.refresh(providerID: provider.id, force: true)

        _ = store.applyPushedLimits(push(0.29 * 100, at: lastLiveRead.addingTimeInterval(60)))

        XCTAssertEqual(shownWeekly(store), 30)
    }

    func testPushesThatFallOnePointAtATimeStillLowerTheShownValue() async {
        let store = makeStore(makeRuntime(), name: "push-slow-fall")
        await store.refresh(providerID: provider.id, force: true)

        _ = store.applyPushedLimits(push(80, at: lastLiveRead.addingTimeInterval(60)))
        _ = store.applyPushedLimits(push(79, at: lastLiveRead.addingTimeInterval(120)))
        XCTAssertEqual(shownWeekly(store), 80)

        _ = store.applyPushedLimits(push(78, at: lastLiveRead.addingTimeInterval(180)))
        XCTAssertEqual(shownWeekly(store), 78)
    }

    func testPushOnePointLowerInTheSameWindowKeepsTheShownValue() async {
        let resetsAt = Date().addingTimeInterval(3_600)
        let runtime = makeRuntime()
        runtime.snapshot = weekly(75, at: lastLiveRead, resetsAt: resetsAt)
        let store = makeStore(runtime, name: "push-same-window")
        await store.refresh(providerID: provider.id, force: true)

        let applied = store.applyPushedLimits(
            push(74, at: lastLiveRead.addingTimeInterval(60), resetsAt: resetsAt.addingTimeInterval(-1))
        )

        XCTAssertEqual(applied, ["weekly"])
        XCTAssertEqual(shownWeekly(store), 75)
    }

    func testPushOnePointLowerInANewWindowIsShown() async {
        let resetsAt = Date().addingTimeInterval(3_600)
        let runtime = makeRuntime()
        runtime.snapshot = weekly(1, at: lastLiveRead, resetsAt: resetsAt)
        let store = makeStore(runtime, name: "push-new-window")
        await store.refresh(providerID: provider.id, force: true)

        _ = store.applyPushedLimits(
            push(0, at: lastLiveRead.addingTimeInterval(60), resetsAt: resetsAt.addingTimeInterval(604_800))
        )

        XCTAssertEqual(shownWeekly(store), 0)
    }

    func testPushFillsARateLimitedCardThatHasNoLimitsYet() async {
        let runtime = makeRuntime()
        var badge = ProviderSnapshot(
            providerID: provider.id, displayName: provider.displayName,
            lines: [.badge(label: "Status", text: "Rate limited")], refreshedAt: lastLiveRead
        )
        badge.limitsAreHeld = true
        runtime.snapshot = badge
        let store = makeStore(runtime, name: "push-badge")
        await store.refresh(providerID: provider.id, force: true)

        let applied = store.applyPushedLimits(push(3, at: lastLiveRead.addingTimeInterval(60)))

        XCTAssertEqual(applied, ["weekly"])
        XCTAssertEqual(shownWeekly(store), 3)
    }
}
