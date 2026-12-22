import Foundation

/// What the pace history popover draws for one limit: its last window, this one and the next one.
/// All values are percent of the limit, 0 to 100.
///
/// The past comes from the recorded history, because the planner can't redraw a plan that ended.
struct PaceHistoryGraph: Equatable {
    typealias Segment = [PacePlanner.LinePoint]

    struct BankedReset: Equatable {
        enum Use { case used, planned }

        let time: Date
        let use: Use

        var label: String {
            switch use {
            case .used: "used"
            case .planned: "use by \(PaceHistoryGraph.dayAndTime(time))"
            }
        }
    }

    static let maximumGap: TimeInterval = 45 * 60
    /// The recorded pace can dip a little when the plan changes. Only a larger fall breaks the pace line.
    private static let largestDip = 0.5

    let span: ClosedRange<Date>
    let now: Date
    let summary: String
    let used: [Segment]
    let pace: [Segment]
    /// Leaves out the start at the edge of the graph, and the ones a banked reset causes.
    let windowStarts: [Date]
    let bankedResets: [BankedReset]
    /// The starts of the windows whose planned reset gives the whole quota a second time.
    let doubleQuotas: [Date]
    let ticks: [Date]
    /// Where usage ends up at the pace line's target if the rate of the last day carries on.
    let projection: PaceProjection?

    init(
        resource: String?, used: Double, window: PacePlanner.Window, plan: PacePlanner.LimitPlan,
        records: [UsageHistoryRecord], now: Date, calendar: Calendar
    ) {
        let history = PaceHistoryWindows(resource: resource, records: records)
        let past = history.windows(before: window)
        let isStarted = !(used == 0 && history.readings.last?.isUnstarted == true)
        let planned = isStarted ? PaceHistoryWindow.planned(plan, window: window, history: history, now: now) : []
        let start = past.last.map(\.window.start) ?? window.start.addingTimeInterval(-window.period)
        let end = planned.last?.corners.last?.time ?? window.resetsAt.addingTimeInterval(window.period)
        let span = start...max(start, end)
        let windows = past + planned

        let bankedResets = (
            history.usedResets.map { BankedReset(time: $0, use: .used) }
                + Self.upcoming(plan).map { BankedReset(time: $0.target, use: .planned) }
        ).filter { span.contains($0.time) }
        let tooClose = end.timeIntervalSince(start) / 200

        self.span = span
        self.now = now
        summary = "\(Int(used.rounded()))% used, pace \(Int(plan.pace.rounded()))%"
        self.used = Self.steps(history.readings.filter { span.contains($0.at) }, used: used, now: now)
        pace = windows.flatMap { Self.climbs($0.corners) }
        windowStarts = windows.map(\.window.start).filter { time in
            time > start
                && !history.usedCredits.contains { abs($0.timeIntervalSince(time)) < tooClose }
                && !bankedResets.contains { $0.use == .planned && $0.time == time }
        }
        self.bankedResets = bankedResets
        doubleQuotas = planned.filter { window in
            bankedResets.contains { $0.use == .planned && window.restartsFromFull(at: $0.time) }
        }.map(\.window.start)
        ticks = Self.ticks(in: span, calendar: calendar)
        projection = PaceProjection(readings: history.readings, used: used, window: window, plan: plan, now: now)
    }

    static func label(_ projection: PaceProjection) -> String {
        let value = "\(Int(projection.end.value.rounded()))%"
        return projection.reachesLimit ? "\(value) \(dayAndTime(projection.end.time))" : value
    }

    private static func dayAndTime(_ time: Date) -> String {
        "\(time.formatted(.dateTime.weekday(.abbreviated))) \(TimeFormatSetting.current.shortTime(time))"
    }

    /// A missed reset can be planned again for the next window. Only that target still matters then.
    private static func upcoming(_ plan: PacePlanner.LimitPlan) -> [PacePlanner.PlannedReset] {
        let next = plan.nextPlannedReset
        let current = plan.plannedReset.flatMap { $0.itemID == next?.itemID ? nil : $0 }
        return [current, next].compactMap { $0 }
    }

    private static func steps(_ readings: [UsageHistoryRecord.Point], used: Double, now: Date) -> [Segment] {
        var points = readings.map { PacePlanner.LinePoint(time: $0.at, value: min($0.used / $0.limit * 100, 100)) }
        if let last = points.last, last.time < now, now.timeIntervalSince(last.time) <= maximumGap {
            points.append(.init(time: now, value: min(used, 100)))
        }
        return points.reduce(into: []) { segments, point in
            guard let last = segments.last?.last, point.time.timeIntervalSince(last.time) <= maximumGap else {
                segments.append([point])
                return
            }
            if point.value != last.value {
                segments[segments.count - 1].append(.init(time: point.time, value: last.value))
            }
            segments[segments.count - 1].append(point)
        }
    }

    /// The pace only drops at a reset, or when a missed one expires. A drop is not part of the line.
    private static func climbs(_ corners: Segment) -> [Segment] {
        corners.reduce(into: []) { segments, corner in
            if let last = segments.last?.last, corner.value >= last.value - largestDip {
                segments[segments.count - 1].append(corner)
            } else {
                segments.append([corner])
            }
        }
    }

    private static func ticks(in span: ClosedRange<Date>, calendar: Calendar) -> [Date] {
        let count = 4
        let length = span.upperBound.timeIntervalSince(span.lowerBound)
        let ticks = (0..<count).compactMap { index -> Date? in
            let time = span.lowerBound.addingTimeInterval(length * (Double(index) + 0.5) / Double(count))
            return usesDays(span)
                ? calendar.date(bySettingHour: 12, minute: 0, second: 0, of: time)
                : calendar.dateInterval(of: .hour, for: time)?.start
        }
        return ticks.enumerated().filter { index, tick in
            span.contains(tick) && (index == 0 || tick != ticks[index - 1])
        }.map(\.element)
    }

    private static func usesDays(_ span: ClosedRange<Date>) -> Bool {
        span.upperBound.timeIntervalSince(span.lowerBound) > 2 * 24 * 60 * 60
    }

    func tickLabel(_ tick: Date) -> String {
        Self.usesDays(span) ? Formatters.monthDayLabel(tick) : TimeFormatSetting.current.shortTime(tick)
    }
}

/// Places the labels of vertical lines, right of their line and with a gap between them.
enum PaceHistoryLabels {
    private static let roundingTolerance: CGFloat = 0.01

    /// `lines` go left to right. A label starts right of its line, slides left when the labels after it
    /// need the room, and right again when the left bound or the label before it needs the room.
    /// `nil` when the labels are wider than the bounds.
    static func resets(
        at lines: [CGFloat], widths: [CGFloat], in bounds: ClosedRange<CGFloat>, gap: CGFloat
    ) -> [ClosedRange<CGFloat>?] {
        let first = place(lines, widths, in: bounds, gap: gap)
        let kept = first.indices.filter { first[$0] != nil }
        guard kept.count < first.count else { return first }
        var placed = Array(repeating: ClosedRange<CGFloat>?.none, count: first.count)
        let again = place(kept.map { lines[$0] }, kept.map { widths[$0] }, in: bounds, gap: gap)
        for (index, range) in zip(kept, again) { placed[index] = range }
        return placed
    }

    private static func place(
        _ lines: [CGFloat], _ widths: [CGFloat], in bounds: ClosedRange<CGFloat>, gap: CGFloat
    ) -> [ClosedRange<CGFloat>?] {
        var limit = bounds.upperBound
        let leftmost = zip(lines, widths).reversed().map { line, width in
            let edge = min(line + gap, limit - width)
            limit = edge - gap
            return edge
        }.reversed()
        var start = bounds.lowerBound
        return zip(leftmost, widths).map { edge, width in
            let placed = max(edge, start)
            guard placed + width <= bounds.upperBound + roundingTolerance else { return nil }
            start = placed + width + gap
            return placed...(placed + width)
        }
    }

    /// The first free space in the window from `start` to `end`. `resets` go left to right.
    static func quota(
        after start: CGFloat, before end: CGFloat, width: CGFloat,
        avoiding resets: [ClosedRange<CGFloat>], gap: CGFloat
    ) -> ClosedRange<CGFloat>? {
        let edge = resets.reduce(start + gap) { edge, reset in
            let isFree = edge + width + gap <= reset.lowerBound || edge >= reset.upperBound + gap
            return isFree ? edge : reset.upperBound + gap
        }
        return edge + width <= end ? edge...(edge + width) : nil
    }
}
