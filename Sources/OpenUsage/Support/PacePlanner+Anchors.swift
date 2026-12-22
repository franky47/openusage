import Foundation

/// Where the pace line starts its current slope, and when that point moves (R4).
extension PacePlanner {
    /// The anchors to append to each limit of `current`, and to record. Empty when nothing moved.
    ///
    /// `previous` is the input of the refresh before, with its anchors. The old line's corners since its
    /// anchor become anchors too, so the drawn past keeps its shape. A used reset gives two anchors at one
    /// time: the old line's value there, then the restart.
    /// `current.limits` must hold the usage read after the reset.
    static func movedAnchors(from previous: Input, to current: Input) -> [LimitID: [Anchor]] {
        let used = anchorsAfterUse(from: previous, to: current)
        return used.isEmpty ? anchorsAfterPlanChange(from: previous, to: current) : used
    }

    private static func anchorsAfterUse(from previous: Input, to current: Input) -> [LimitID: [Anchor]] {
        let claudeResets = current.usedResets.filter { $0.kind != .codexCredit }
        guard let use = claudeResets.max(by: { $0.usedAt < $1.usedAt }) else { return [:] }
        let before = plan(previous, at: use.usedAt)

        return current.limits.reduce(into: [:]) { moved, entry in
            let (id, limit) = entry
            guard use.usedAt >= limit.window.start, use.usedAt < limit.window.resetsAt,
                  !limit.anchors.contains(where: { $0.time >= use.usedAt }) else { return }
            var anchors: [Anchor] = []
            if let old = previous.limits[id], old.window.isSame(as: limit.window), let plan = before[id] {
                anchors = corners(of: plan, before: use.usedAt, used: old.used)
                anchors.append(Anchor(time: use.usedAt, value: plan.pace, used: old.used))
            }
            let keepsUsage = use.kind == .fableOnly && id == .weekly
            let isMeasuredAtUse = keepsUsage || use.usedAt >= current.now
            anchors.append(Anchor(
                time: use.usedAt, value: keepsUsage ? limit.used : 0, used: isMeasuredAtUse ? limit.used : 0
            ))
            moved[id] = anchors
        }
    }

    private static func anchorsAfterPlanChange(from previous: Input, to current: Input) -> [LimitID: [Anchor]] {
        let before = plan(previous)
        let beforeAtNow = plan(previous, at: current.now)
        let after = plan(current)

        return current.limits.reduce(into: [:]) { moved, entry in
            let (id, limit) = entry
            guard let old = previous.limits[id], old.window.isSame(as: limit.window),
                  !isSamePlan(before[id]?.plannedReset, after[id]?.plannedReset),
                  let plan = beforeAtNow[id] else { return }
            moved[id] = corners(of: plan, before: current.now, used: old.used)
                + [Anchor(time: current.now, value: plan.pace, used: limit.used)]
        }
    }

    private static func corners(of plan: LimitPlan, before time: Date, used: Double) -> [Anchor] {
        plan.line.points.filter { $0.time > plan.anchor.time && $0.time < time }
            .map { Anchor(time: $0.time, value: $0.value, used: used) }
    }

    /// A target follows its window end, which can move by a second between two answers.
    private static func isSamePlan(_ first: PlannedReset?, _ second: PlannedReset?) -> Bool {
        guard let first, let second else { return first == nil && second == nil }
        return first.itemID == second.itemID
            && abs(first.target.timeIntervalSince(second.target)) < windowTolerance
    }
}

extension PacePlanner.LimitPlan {
    var hasMovedAnchor: Bool { anchor.time != line.points.first?.time }
}

extension PacePlanner.Limit {
    /// An anchor in the first minute is as good as the window start, and could belong to the window before.
    private var windowAnchors: [PacePlanner.Anchor] {
        let earliest = window.start.addingTimeInterval(PacePlanner.windowTolerance)
        return anchors.filter { $0.time >= earliest && $0.time < window.resetsAt }
    }

    private var startAnchor: PacePlanner.Anchor {
        .init(time: window.start, value: 0, used: 0)
    }

    var currentAnchor: PacePlanner.Anchor { windowAnchors.last ?? startAnchor }

    /// The line's corners before the current anchor.
    var pastPoints: [PacePlanner.LinePoint] {
        ([startAnchor] + windowAnchors).dropLast().map { .init(time: $0.time, value: $0.value) }
    }
}
