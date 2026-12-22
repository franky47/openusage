import Foundation

extension WidgetData {
    /// Shown where the row has no other pace text. `nil` without a running window.
    func paceText(at now: Date = Date()) -> String? {
        runningPace(at: now).map { "pace \(Int($0.plan.pace.rounded()))%" }
    }

    func paceHistoryGraph(
        resource: String?, records: [UsageHistoryRecord], now: Date = Date(), calendar: Calendar = .current
    ) -> PaceHistoryGraph? {
        guard let limit, let (window, plan) = runningPace(at: now) else { return nil }
        return PaceHistoryGraph(
            resource: resource, used: used / limit * 100, window: window, plan: plan,
            records: records, now: now, calendar: calendar
        )
    }

    private func runningPace(at now: Date) -> (window: PacePlanner.Window, plan: PacePlanner.LimitPlan)? {
        guard hasData, let limit, limit > 0, let resetsAt, let periodDurationMs, periodDurationMs > 0,
              !isFreshSessionWindow(now: now) else { return nil }
        let window = PacePlanner.Window(resetsAt: resetsAt, period: TimeInterval(periodDurationMs) / 1_000)
        return (plannedPace?.plan(at: now) ?? .init(plainWindow: window, at: now)).map { (window, $0) }
    }
}

extension WidgetDataStore {
    func paceHistoryGraph(for descriptor: WidgetDescriptor, data: WidgetData) -> PaceHistoryGraph? {
        data.paceHistoryGraph(
            resource: descriptor.limitResources.first { $0.kind == .consumption }?.key,
            records: usageRecords(descriptor.providerID)
        )
    }
}
