import Foundation

/// The pace line of one window, corner by corner. A drop is two corners at one time.
struct PaceHistoryWindow {
    let window: PacePlanner.Window
    let corners: [PacePlanner.LinePoint]

    /// This window and the next one: recorded up to now, planned after that.
    static func planned(
        _ plan: PacePlanner.LimitPlan, window: PacePlanner.Window, history: PaceHistoryWindows, now: Date
    ) -> [Self] {
        let points = plan.line.points
        let runsToItsEnd = points.contains { isSameTime($0.time, window.resetsAt) }
        let nextStart = runsToItsEnd ? window.resetsAt : plan.plannedReset?.target ?? window.resetsAt
        let split = points.lastIndex { isSameTime($0.time, nextStart) && $0.value == 0 } ?? points.endIndex
        // A rounded period can put the window start a little after now.
        let present = max(now, window.start)
        let current = Self(
            window: window,
            corners: history.corners(of: window, before: present)
                + [.init(time: present, value: plan.pace)]
                + points[..<split].filter { $0.time > present }
        )
        guard split < points.endIndex else { return [current] }
        let next = Self(
            window: .init(resetsAt: nextStart.addingTimeInterval(window.period), period: window.period),
            corners: Array(points[split...])
        )
        return [current, next]
    }

    func restartsFromFull(at time: Date) -> Bool {
        zip(corners, corners.dropFirst()).contains { before, after in
            before.time == time && after.time == time && before.value == 100 && after.value == 0
        }
    }

    private static func isSameTime(_ first: Date, _ second: Date) -> Bool {
        abs(first.timeIntervalSince(second)) < PacePlanner.windowTolerance
    }
}

/// The recorded windows of one limit of one card.
struct PaceHistoryWindows {
    /// Codex and the imported log report a window that did not start as one that started minutes ago.
    private static let idleWindowAge: TimeInterval = 30 * 60
    /// A month can be shorter than its period, so its window can start before the last one ends.
    private static let largestOverlap = 0.1

    let readings: [UsageHistoryRecord.Point]
    /// When a banked reset that clears this limit was used.
    let usedResets: [Date]
    /// The ones of `usedResets` that started a new window.
    let usedCredits: [Date]
    private let anchors: [UsageHistoryRecord.Anchor]

    /// `records` are those of one card, oldest first.
    init(resource: String?, records: [UsageHistoryRecord]) {
        readings = records.compactMap {
            if case .point(let point) = $0, point.resource == resource, point.limit > 0 { point } else { nil }
        }
        anchors = records.compactMap {
            if case .anchor(let anchor) = $0, anchor.resource == resource { anchor } else { nil }
        }
        let isPlanned = resource.flatMap(PacePlanner.LimitID.init) != nil
        let uses = records.compactMap { record -> UsageHistoryRecord.ResetUsed? in
            guard case .resetUsed(let use) = record else { return nil }
            return use.resources.contains { $0 == resource } || isPlanned && use.resources.isEmpty ? use : nil
        }
        usedResets = uses.map(\.at)
        usedCredits = uses.filter { ProviderAccountID.family(of: $0.cardID) == "codex" }.map(\.at)
    }

    /// The windows before `current` that reach past `earliest`, oldest first.
    func windows(before current: PacePlanner.Window, since earliest: Date) -> [PaceHistoryWindow] {
        let latestStart = current.start.addingTimeInterval(-PacePlanner.windowTolerance)
        let past = readings.filter { reading in
            guard let window = reading.window, !window.isSame(as: current),
                  window.resetsAt > earliest, window.start < latestStart else { return false }
            return reading.used > 0 || reading.at.timeIntervalSince(window.start) >= Self.idleWindowAge
        }
        let lastReadings = past.reduce(into: [UsageHistoryRecord.Point]()) { kept, reading in
            guard let window = reading.window else { return }
            kept.removeAll { Self.isReplaced($0, by: window) }
            kept.append(reading)
        }
        return lastReadings.compactMap { last in last.window.map { pastWindow($0, last: last) } }
    }

    private func pastWindow(_ window: PacePlanner.Window, last: UsageHistoryRecord.Point) -> PaceHistoryWindow {
        let earlyEnd = readings.first { $0.at > last.at }.map(\.at).flatMap {
            $0 < window.resetsAt.addingTimeInterval(-PacePlanner.windowTolerance) ? $0 : nil
        }
        let end: [PacePlanner.LinePoint] = earlyEnd == nil ? [.init(time: window.resetsAt, value: 100)] : []
        return .init(window: window, corners: corners(of: window, before: earlyEnd ?? window.resetsAt) + end)
    }

    /// A rolling limit moves its reset time while in use. Its windows overlap, and only the last one counts.
    private static func isReplaced(_ reading: UsageHistoryRecord.Point, by window: PacePlanner.Window) -> Bool {
        reading.window?.isSame(as: window) == true
            || reading.at.timeIntervalSince(window.start) > window.period * largestOverlap
    }

    func corners(of window: PacePlanner.Window, before end: Date) -> [PacePlanner.LinePoint] {
        let earliest = window.start.addingTimeInterval(PacePlanner.windowTolerance)
        let restarts = anchors.filter { $0.at >= earliest && $0.at < end }
            .map { PacePlanner.LinePoint(time: $0.at, value: $0.value) }
        let recorded = readings.compactMap { reading -> PacePlanner.LinePoint? in
            guard reading.at >= window.start, reading.at < end,
                  let pace = reading.pace, reading.window?.isSame(as: window) == true,
                  !restarts.contains(where: { isLagging(reading.at, behind: $0.time) }) else { return nil }
            return .init(time: reading.at, value: pace)
        }
        return [.init(time: window.start, value: 0)] + (restarts + recorded).sorted { $0.time < $1.time }
    }

    /// Right after a claim the recorded pace still follows the old line.
    private func isLagging(_ time: Date, behind restart: Date) -> Bool {
        (0..<CardPaceHistory.meterLag).contains(time.timeIntervalSince(restart))
    }
}
