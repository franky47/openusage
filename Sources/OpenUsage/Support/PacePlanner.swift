import Foundation

/// Plans the pace line of one card around its banked resets: which window each reset goes into, when to
/// use it, and the line that gets there. All values are percent of the limit, 0 to 100.
///
/// Pure logic (no SwiftUI, no I/O). The rules live in `docs/research/usage-history-pace-plan.md`.
enum PacePlanner {
    /// Two window ends closer than this are the same window: the API reports 03:59:59 and 04:00:00.
    static let windowTolerance: TimeInterval = 60

    /// Raw values are the resource keys of `/v1/limits`.
    enum LimitID: String, CaseIterable, Sendable {
        case weekly
        case fable
    }

    struct Window: Hashable, Sendable {
        let resetsAt: Date
        let period: TimeInterval

        var start: Date { resetsAt.addingTimeInterval(-period) }

        func plainValue(at time: Date) -> Double {
            min(max(100 * time.timeIntervalSince(start) / period, 0), 100)
        }

        func isSame(as other: Window) -> Bool {
            abs(resetsAt.timeIntervalSince(other.resetsAt)) < windowTolerance
        }
    }

    struct Anchor: Hashable, Sendable {
        let time: Date
        let value: Double
        let used: Double
    }

    struct Limit: Hashable, Sendable {
        var window: Window
        var used: Double
        /// Oldest first. Anchors from earlier windows are ignored.
        var anchors: [Anchor]
    }

    enum ResetKind: Sendable {
        case weekly
        case fableOnly
        case codexCredit
    }

    struct ResetItem: Hashable, Sendable {
        let id: String
        let expiresAt: Date
        let kind: ResetKind
    }

    struct UsedReset: Hashable, Sendable {
        let usedAt: Date
        let kind: ResetKind
    }

    struct Input: Hashable, Sendable {
        /// Only the limits with a reported window.
        var limits: [LimitID: Limit]
        var resets: [ResetItem]
        var usedResets: [UsedReset]
        var now: Date
        var calendar: Calendar
    }

    struct PlannedReset: Equatable, Sendable {
        let itemID: String
        let target: Date
    }

    struct LimitPlan: Equatable, Sendable {
        let pace: Double
        let plain: Double
        let anchor: Anchor
        /// Stays set after a missed target, until the reset expires.
        let plannedReset: PlannedReset?
        let nextPlannedReset: PlannedReset?
        /// From the start of this window to the end of the next one. A drop is two points at one time.
        let line: Line
    }

    /// The plan of each limit whose window is still running.
    static func plan(_ input: Input) -> [LimitID: LimitPlan] {
        plan(input, at: input.now)
    }

    /// The plan of `input.now`, read at another time. A reset that expires in between keeps its place, because
    /// the next plan needs an anchor first.
    static func plan(_ input: Input, at time: Date) -> [LimitID: LimitPlan] {
        let resets = input.resets.filter { input.now < $0.expiresAt }
        let running = input.limits.filter { $0.value.window.period > 0 && time < $0.value.window.resetsAt }
        let stages = running.mapValues { Stage(window: $0.window, anchor: $0.currentAnchor) }
        let placement = firstWindowPlacement(
            of: resets, in: stages,
            isFirstWindowTaken: running.values.contains { hasUsedReset(input.usedResets, in: $0.window) },
            calendar: input.calendar
        )

        let isMissed = placement.map { time > $0.target } ?? false
        let nextStages = stages.mapValues { stage in
            guard let placement, placement.item.kind == .codexCredit, !isMissed else { return stage.next }
            return Stage(windowStart: placement.target, period: stage.window.period)
        }
        let nextPlacement = firstWindowPlacement(
            of: isMissed ? resets : resets.filter { $0 != placement?.item },
            in: nextStages, isFirstWindowTaken: false, calendar: input.calendar
        )

        return running.reduce(into: [:]) { plans, entry in
            let (id, limit) = entry
            guard let stage = stages[id], let nextStage = nextStages[id] else { return }
            let own = placement.flatMap { $0.applies(to: id, in: stages) ? $0 : nil }
            let ownNext = nextPlacement.flatMap { $0.applies(to: id, in: nextStages) ? $0 : nil }
            let ahead = Line(limit: id, stage: stage, placement: own, isMissed: isMissed)
            let next = Line(limit: id, stage: nextStage, placement: ownNext, isMissed: false)
            plans[id] = LimitPlan(
                pace: ahead.value(at: time),
                plain: limit.window.plainValue(at: time),
                anchor: stage.anchor,
                plannedReset: own.flatMap { time < $0.item.expiresAt ? $0.plannedReset : nil },
                nextPlannedReset: ownNext?.plannedReset,
                line: Line(points: limit.pastPoints + ahead.points + next.points)
            )
        }
    }

    /// A Codex credit ends its window when used, so it never takes the window it started.
    private static func hasUsedReset(_ used: [UsedReset], in window: Window) -> Bool {
        used.contains { $0.kind != .codexCredit && $0.usedAt >= window.start && $0.usedAt < window.resetsAt }
    }
}
