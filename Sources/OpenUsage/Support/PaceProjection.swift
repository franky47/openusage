import Foundation

/// Where usage ends up if the rate of use of the last day carries on. Values are percent of the limit.
struct PaceProjection: Equatable, Sendable {
    static let rateSpan: TimeInterval = 24 * 60 * 60
    /// A few readings after a reset give a wild rate.
    static let shortestSpan: TimeInterval = 6 * 60 * 60
    private static let day: TimeInterval = 24 * 60 * 60

    let ratePerDay: Double
    let start: PacePlanner.LinePoint
    /// At the target, or earlier at 100%.
    let end: PacePlanner.LinePoint
    let target: Date

    var reachesLimit: Bool { end.time < target }
    var unused: Double { 100 - end.value }

    /// `readings` go oldest first. Only the ones since the last reset count: since the window start, and
    /// since the last fall in usage.
    init?(readings: [PacePlanner.LinePoint], used: PacePlanner.LinePoint, windowStart: Date, target: Date) {
        let points = readings.filter { $0.time >= windowStart && $0.time < used.time } + [used]
        let restart = points.indices.dropFirst().last { points[$0].value < points[$0 - 1].value } ?? 0
        let earliest = used.time.addingTimeInterval(-Self.rateSpan)
        guard let base = points[restart...].first(where: { $0.time >= earliest }),
              used.time.timeIntervalSince(base.time) >= Self.shortestSpan, target > used.time else { return nil }

        let value = min(used.value, 100)
        let rate = (used.value - base.value) / used.time.timeIntervalSince(base.time) * Self.day
        let atTarget = value + rate * target.timeIntervalSince(used.time) / Self.day
        ratePerDay = rate
        start = .init(time: used.time, value: value)
        if value >= 100 {
            end = .init(time: used.time, value: 100)
        } else if atTarget > 100 {
            end = .init(time: used.time.addingTimeInterval((100 - value) / rate * Self.day), value: 100)
        } else {
            end = .init(time: target, value: atTarget)
        }
        self.target = target
    }

    /// The use-by time of the planned reset, else the window's reset.
    static func target(of plan: PacePlanner.LimitPlan, window: PacePlanner.Window, now: Date) -> Date {
        plan.plannedReset.map(\.target).flatMap { $0 > now ? $0 : nil } ?? window.resetsAt
    }
}

extension PaceProjection {
    /// `readings` are those of one limit, oldest first. `used` is the share of the limit used now.
    /// A month is not always the period the provider reports, so readings of another window can start
    /// after `window.start`.
    init?(
        readings: [UsageHistoryRecord.Point], used: Double, window: PacePlanner.Window,
        plan: PacePlanner.LimitPlan, now: Date
    ) {
        let ownWindow = readings.filter { reading in
            reading.resetsAt.map { abs($0.timeIntervalSince(window.resetsAt)) < PacePlanner.windowTolerance } ?? true
        }
        self.init(
            readings: ownWindow.map { .init(time: $0.at, value: $0.used / $0.limit * 100) },
            used: .init(time: now, value: used), windowStart: window.start,
            target: Self.target(of: plan, window: window, now: now)
        )
    }
}
