import Foundation

/// The plan of one exported resource, for any limit with a window.
extension PacePlanner.Input {
    /// `nil` when this input doesn't plan that window.
    func plan(for resource: String, window: PacePlanner.Window, at now: Date) -> PacePlanner.LimitPlan? {
        guard let id = PacePlanner.LimitID(rawValue: resource),
              let limit = limits[id], limit.window.isSame(as: window) else { return nil }
        return PacePlanner.plan(self, at: now)[id]
    }
}

extension PacePlanner.LimitPlan {
    /// The plain line of a limit that no reset clears. `nil` after the window ends.
    init?(plainWindow window: PacePlanner.Window, at now: Date) {
        let input = PacePlanner.Input(
            limits: [.weekly: .init(window: window, used: 0, anchors: [])],
            resets: [], usedResets: [], now: now, calendar: .current
        )
        guard let plan = PacePlanner.plan(input)[.weekly] else { return nil }
        self = plan
    }
}

extension PacePlanner.Window {
    /// `nil` for a line without a reset window.
    init?(line: MetricLine) {
        guard case .progress(_, _, _, _, let resetsAt?, let periodMs?, _) = line, periodMs > 0 else { return nil }
        self.init(resetsAt: resetsAt, period: TimeInterval(periodMs) / 1_000)
    }
}
