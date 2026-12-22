import XCTest
@testable import OpenUsage

/// "Use Your Reset" through `WidgetDataStore.evaluateNotifications`, with only that alert turned on.
@MainActor
final class WidgetDataStoreResetAlertTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    private final class State {
        var posts: [(idPrefix: String, subtitle: String)] = []
        var isProviderEnabled = true
        var records: [UsageHistoryRecord] = []
    }

    private final class Runtime: ProviderRuntime {
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        let widgetDescriptors: [WidgetDescriptor] = []
        func refresh() async -> ProviderSnapshot { .init(providerID: "claude", displayName: "Claude", lines: []) }
    }

    private let now = utc("2026-12-24T12:00:00Z")
    private let state = State()

    private func makeDefaults(_ name: String) -> UserDefaults {
        let suite = "WidgetDataStoreResetAlertTests.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeStore(isOn: Bool, name: String = #function) -> WidgetDataStore {
        let settings = NotificationSettingsStore(defaults: makeDefaults("\(name).settings"))
        settings.useYourReset = isOn
        let defaults = makeDefaults(name)
        let runtime = Runtime()
        let store = WidgetDataStore(
            registry: WidgetRegistry(providers: [runtime.provider], descriptors: []),
            providers: [runtime],
            cache: ProviderSnapshotCache(userDefaults: defaults, storageKey: "snapshots", ttl: 600, now: { Date() }),
            defaults: defaults,
            isProviderEnabled: { [state] _ in state.isProviderEnabled },
            notificationSettings: { settings },
            postNotification: { [state] idPrefix, _, subtitle, _ in
                state.posts.append((idPrefix, subtitle))
                return true
            }
        )
        let input = Fixture.claudeInput(
            now: "2026-12-24T12:00:00Z", used: 100, resets: [Fixture.weekly("2026-12-25T07:59:00Z")]
        )
        store.paceInput = { $0 == "claude" ? input : nil }
        store.usageRecords = { [state] _ in state.records }
        return store
    }

    func testItAlertsOnceForACardWithoutVisibleRows() async {
        let store = makeStore(isOn: true)
        await store.evaluateNotifications(now: now)
        await store.evaluateNotifications(now: now)

        XCTAssertEqual(state.posts.map(\.idPrefix), ["claude.useYourReset"])
        XCTAssertEqual(state.posts.first?.subtitle, "Claude Weekly")
    }

    func testItStaysQuietWhenTheToggleIsOff() async {
        await makeStore(isOn: false).evaluateNotifications(now: now)

        XCTAssertTrue(state.posts.isEmpty)
    }

    func testItStaysQuietForAProviderThatIsOff() async {
        state.isProviderEnabled = false
        await makeStore(isOn: true).evaluateNotifications(now: now)

        XCTAssertTrue(state.posts.isEmpty)
    }

    func testItStaysQuietRightAfterAClaim() async {
        state.records = [
            .resetUsed(.init(at: now.addingTimeInterval(-60), cardID: "claude", itemID: "weekly#1", resources: []))
        ]
        await makeStore(isOn: true).evaluateNotifications(now: now)

        XCTAssertTrue(state.posts.isEmpty)
    }
}
