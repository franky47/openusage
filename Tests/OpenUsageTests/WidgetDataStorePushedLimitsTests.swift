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

    private func weekly(_ used: Double, at time: Date, held: Bool = false) -> ProviderSnapshot {
        var snapshot = ProviderSnapshot(
            providerID: provider.id,
            displayName: provider.displayName,
            lines: [.progress(label: "Weekly", used: used, limit: 100, format: .percent)],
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

    private func push(_ used: Double, at time: Date) -> LocalLimitsPush.Request {
        .init(cardID: provider.id, source: "test", limits: [
            "weekly": PushedLimit(used: used, limit: 100, resetsAt: nil, observedAt: time)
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
