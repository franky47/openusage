import Foundation

/// The shape of the pace line (R3) and what a missed target does to it (R6).
extension PacePlanner {
    struct LinePoint: Equatable, Sendable {
        let time: Date
        let value: Double
    }

    struct Line: Equatable, Sendable {
        let points: [LinePoint]

        /// Straight between points, flat outside them. At a drop, the value before the drop.
        func value(at time: Date) -> Double {
            for (from, to) in zip(points, points.dropFirst()) where time <= to.time {
                let span = to.time.timeIntervalSince(from.time)
                guard span > 0, time > from.time else { return from.value }
                return from.value + (to.value - from.value) * time.timeIntervalSince(from.time) / span
            }
            return points[points.count - 1].value
        }
    }
}

extension PacePlanner.Line {
    init(
        limit: PacePlanner.LimitID, stage: PacePlanner.Stage, placement: PacePlanner.Placement?, isMissed: Bool
    ) {
        typealias Point = PacePlanner.LinePoint
        let start = Point(time: stage.anchor.time, value: stage.anchor.value)
        let end = Point(time: stage.window.resetsAt, value: 100)
        guard let placement else {
            points = [start, end]
            return
        }

        let target = placement.target
        let givesBackHalf = placement.item.kind == .fableOnly && limit == .weekly
        let peak = givesBackHalf ? Self.weeklyPeak(at: target, stage: stage) : 100
        let climb = [start, Point(time: target, value: peak)]

        if isMissed {
            let holdEnd = min(placement.item.expiresAt, end.time)
            let hold = climb + [Point(time: holdEnd, value: peak)]
            points = holdEnd == end.time
                ? hold
                : hold + [Point(time: holdEnd, value: stage.window.plainValue(at: holdEnd)), end]
        } else if placement.item.kind == .codexCredit {
            points = climb
        } else {
            points = climb + [Point(time: target, value: givesBackHalf ? peak - 50 : 0), end]
        }
    }

    /// A Fable-only reset gives back 50 weekly points, so the window holds 150.
    private static func weeklyPeak(at target: Date, stage: PacePlanner.Stage) -> Double {
        let anchor = stage.anchor
        let fraction = target.timeIntervalSince(anchor.time) / stage.window.resetsAt.timeIntervalSince(anchor.time)
        return min(max(anchor.value + (150 - anchor.value) * fraction, 50), 100)
    }
}
