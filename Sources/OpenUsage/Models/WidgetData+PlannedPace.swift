import Foundation

/// The pace plan behind one row, kept as planner input so the row can follow the clock between refreshes.
struct PlannedPace: Hashable {
    private let input: PacePlanner.Input
    private let resource: String
    private let window: PacePlanner.Window

    /// `nil` when `input` doesn't plan this row's window.
    init?(input: PacePlanner.Input, resource: String, data: WidgetData) {
        guard let resetsAt = data.resetsAt, let periodMs = data.periodDurationMs else { return nil }
        window = .init(resetsAt: resetsAt, period: TimeInterval(periodMs) / 1_000)
        self.input = input
        self.resource = resource
        guard plan(at: input.now) != nil else { return nil }
    }

    func plan(at now: Date) -> PacePlanner.LimitPlan? {
        input.plan(for: resource, window: window, at: now)
    }
}

/// The row paces against the time to use a planned reset, or against the window end once the line restarted
/// inside the window.
extension WidgetData {
    private struct Target {
        let plan: PacePlanner.LimitPlan
        let time: Date
        /// The line's value at the target, 0...1 of the limit.
        let ceiling: Double
    }

    private func target(at now: Date) -> Target? {
        guard hasData, let plan = plannedPace?.plan(at: now) else { return nil }
        if let time = plan.plannedReset?.target {
            return Target(plan: plan, time: time, ceiling: plan.line.value(at: time) / 100)
        }
        guard plan.hasMovedAnchor, let resetsAt else { return nil }
        return Target(plan: plan, time: resetsAt, ceiling: 1)
    }

    /// `nil` when the pace line is the plain line.
    func plannedMeterState(now: Date) -> MeterState? {
        guard let target = target(at: now), let limit, limit > 0 else { return nil }
        let level = absoluteLevelState(used: used, limit: limit)
        guard now <= target.time, let rate = usageRate(since: target.plan.anchor, limit: limit, now: now) else {
            return level
        }
        let share = used / limit
        let projected = share + rate * target.time.timeIntervalSince(now)
        if projected <= target.ceiling * 0.9 { return .healthy(projectedFraction: projected) }
        guard share >= Pace.minimumTrustedShare else { return level }
        let spare = Self.percent(target.ceiling - projected)
        guard spare < 1 else { return .closeToLimit(spare: "~\(spare)% spare", projectedFraction: projected) }
        let runsOutAt = now.addingTimeInterval((1 - share) / rate)
        let eta = runsOutAt < target.time
            ? Formatters.deadlineLabel("Limit", at: runsOutAt, mode: resetDisplayMode, now: now) : nil
        return .runningOut(eta: eta, projectedFraction: projected)
    }

    /// `nil` when the pace line is the plain line.
    func plannedPaceTick(now: Date) -> Double? {
        guard let pace = target(at: now)?.plan.pace else { return nil }
        return displayMode == .remaining ? 1 - pace / 100 : pace / 100
    }

    /// Where usage lands at the target of a planned reset, or at the reset without one.
    func projectionNote(for state: MeterState, now: Date = Date()) -> String? {
        guard let target = target(at: now), target.plan.plannedReset != nil else { return state.tooltip }
        let ceiling = target.ceiling
        switch state {
        case .noData, .level, .spent:
            return state.tooltip
        case .healthy(let projected):
            return "~\(Self.percent(ceiling - projected))% left at target"
        case .closeToLimit(_, let projected):
            return "~\(Self.percent(projected))% used at target"
        case .runningOut(_, let projected):
            guard projected > ceiling else { return "~\(Self.percent(ceiling))% used at target" }
            let over = max(1, Self.percent(projected - ceiling))
            return "~\(over)% over \(ceiling < 1 ? "pace" : "limit") at target"
        }
    }

    /// Share of the limit used per second since the anchor. `nil` when there's too little to go by.
    private func usageRate(since anchor: PacePlanner.Anchor, limit: Double, now: Date) -> Double? {
        guard used > 0, let periodDurationMs else { return nil }
        let elapsed = now.timeIntervalSince(anchor.time)
        guard elapsed >= Pace.minimumElapsed(periodDuration: TimeInterval(periodDurationMs) / 1_000) else { return nil }
        return max(0, used / limit - anchor.used / 100) / elapsed
    }

    private static func percent(_ fraction: Double) -> Int { Int((fraction * 100).rounded()) }
}

extension WidgetDataStore {
    func plannedPace(for descriptor: WidgetDescriptor, data: WidgetData) -> PlannedPace? {
        guard data.hasData, let resource = descriptor.limitResources.first(where: { $0.kind == .consumption })?.key,
              let input = paceInput(descriptor.providerID) else { return nil }
        return PlannedPace(input: input, resource: resource, data: data)
    }
}
