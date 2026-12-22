import Foundation

/// One Claude or Codex card's usage history, read as input for the pace planner.
struct CardPaceHistory {
    /// The meters can lag this long behind a claim.
    static let meterLag: TimeInterval = 10 * 60
    /// A weekly reset leaves weekly usage near zero. More than this after a reset of unknown type means
    /// it cleared only Fable.
    private static let clearedUsage: Double = 5

    let cardID: String
    private var records: [UsageHistoryRecord]

    init?(cardID: String, history: [UsageHistoryRecord]) {
        guard ["claude", "codex"].contains(ProviderAccountID.family(of: cardID)) else { return nil }
        self.cardID = cardID
        records = history.filter { $0.cardID == cardID }
    }

    mutating func add(_ new: [UsageHistoryRecord]) {
        new.forEach { records.add($0) }
    }

    /// The plan's input for a reading, and the anchors that moved since the reading before it.
    ///
    /// A claim counts only once the meters show it. Until then the plan from before the claim goes on.
    func plan(
        points: [UsageHistoryRecord.Point], now: Date, calendar: Calendar
    ) -> (input: PacePlanner.Input, moved: [UsageHistoryRecord.Anchor]) {
        var current = input(points: points, before: .distantFuture, now: now, calendar: calendar)
        let use = unanchoredUse(in: current)
        if let use, !metersShow(use, points: points, now: now) {
            return (input(points: points, before: use.at, now: now, calendar: calendar), [])
        }
        let last = lastInput(before: use?.at ?? now, calendar: calendar)
        let movedSinceLast = last.map { PacePlanner.movedAnchors(from: $0, to: current) } ?? [:]
        let movedByNewReset = withoutMissedReset(current).map { PacePlanner.movedAnchors(from: $0, to: current) } ?? [:]
        let knowsResets = knowsResets(before: now)
        let moved = current.limits.keys.reduce(into: [PacePlanner.LimitID: [PacePlanner.Anchor]]()) { moved, id in
            let continuesLast = use != nil || knowsResets && last?.sharesWindow(of: id, with: current) == true
            moved[id] = continuesLast ? movedSinceLast[id] : movedByNewReset[id]
        }
        moved.forEach { id, anchors in current.limits[id]?.anchors += anchors }
        return (current, moved.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { id, anchors in
            anchors.map {
                .init(at: $0.time, cardID: cardID, resource: id.rawValue, value: $0.value, used: $0.used)
            }
        })
    }

    /// The plan's input as of the last reading. An anchor that is due waits for the next refresh.
    func lastPlan(calendar: Calendar) -> PacePlanner.Input? {
        let points = lastPoints(before: .distantFuture)
        guard let now = points.map(\.at).max() else { return nil }
        let current = input(points: points, before: .distantFuture, now: now, calendar: calendar)
        guard let use = unanchoredUse(in: current), !metersShow(use, points: points, now: now) else { return current }
        return input(points: points, before: use.at, now: now, calendar: calendar)
    }

    /// A reset first seen after its target appears now. It wasn't missed.
    private func withoutMissedReset(_ input: PacePlanner.Input) -> PacePlanner.Input? {
        let known = Set(items(before: input.now).filter { $0.type.planned != nil }.map(\.id))
        let planned = PacePlanner.plan(input).values.compactMap(\.plannedReset)
        guard planned.contains(where: { $0.target < input.now && !known.contains($0.itemID) }) else { return nil }
        var input = input
        input.resets = []
        return input
    }

    private func lastInput(before cutoff: Date, calendar: Calendar) -> PacePlanner.Input? {
        guard let now = records.map(\.at).filter({ $0 < cutoff }).max() else { return nil }
        return input(points: lastPoints(before: cutoff), before: cutoff, now: now, calendar: calendar)
    }

    private func input(
        points: [UsageHistoryRecord.Point], before cutoff: Date, now: Date, calendar: Calendar
    ) -> PacePlanner.Input {
        var limits: [PacePlanner.LimitID: PacePlanner.Limit] = [:]
        for point in points where !point.isUnstarted && point.limit > 0 {
            guard let id = PacePlanner.LimitID(rawValue: point.resource), let window = point.window else { continue }
            limits[id] = .init(
                window: window,
                used: point.used / point.limit * 100,
                anchors: anchors(of: point.resource, before: cutoff)
            )
        }
        let weeklyUsed = limits[.fable] == nil ? 0 : limits[.weekly]?.used ?? 0
        return PacePlanner.Input(
            limits: limits,
            resets: items(before: cutoff).compactMap { item in
                item.type.planned.map { .init(id: item.id, expiresAt: item.expiresAt, kind: $0) }
            },
            usedResets: uses(before: cutoff).map {
                .init(usedAt: $0.at, kind: kind(of: $0, weeklyUsed: weeklyUsed))
            },
            now: now, calendar: calendar
        )
    }

    // MARK: - Used resets

    private var isCodex: Bool { ProviderAccountID.family(of: cardID) == "codex" }

    /// The last reset used in a running window whose line didn't move since. A Codex credit starts a new
    /// window that needs no anchor, so it counts only while the old window is still reported.
    private func unanchoredUse(in input: PacePlanner.Input) -> UsageHistoryRecord.ResetUsed? {
        guard let use = uses(before: .distantFuture).max(by: { $0.at < $1.at }) else { return nil }
        let windowsBefore = lastPoints(before: use.at).compactMap(\.window)
        let isOpen = input.limits.values.contains { limit in
            use.at >= limit.window.start && use.at < limit.window.resetsAt
                && !limit.anchors.contains { $0.time >= use.at }
                && (!isCodex || windowsBefore.contains { $0.isSame(as: limit.window) })
        }
        return isOpen ? use : nil
    }

    private func metersShow(
        _ use: UsageHistoryRecord.ResetUsed, points: [UsageHistoryRecord.Point], now: Date
    ) -> Bool {
        let before = lastPoints(before: use.at)
        if before.isEmpty || now.timeIntervalSince(use.at) >= Self.meterLag { return true }
        return !isCodex && points.contains { point in
            before.contains { $0.resource == point.resource && $0.used - point.used >= 1 }
        }
    }

    private func kind(of use: UsageHistoryRecord.ResetUsed, weeklyUsed: Double) -> PacePlanner.ResetKind {
        if isCodex { return .codexCredit }
        for case .resets(let resets) in records.reversed() {
            if let kind = resets.items.first(where: { $0.id == use.itemID })?.type.planned { return kind }
        }
        return weeklyUsed < Self.clearedUsage ? .weekly : .fableOnly
    }

    // MARK: - Reading the records

    private func lastPoints(before cutoff: Date) -> [UsageHistoryRecord.Point] {
        PacePlanner.LimitID.allCases.compactMap { id in
            for case .point(let point) in records.reversed()
            where point.resource == id.rawValue && point.at < cutoff { return point }
            return nil
        }
    }

    private func anchors(of resource: String, before cutoff: Date) -> [PacePlanner.Anchor] {
        records.compactMap {
            guard case .anchor(let anchor) = $0, anchor.resource == resource, anchor.at < cutoff else { return nil }
            return .init(time: anchor.at, value: anchor.value, used: anchor.used)
        }
    }

    private func uses(before cutoff: Date) -> [UsageHistoryRecord.ResetUsed] {
        records.compactMap {
            if case .resetUsed(let use) = $0, use.at < cutoff { use } else { nil }
        }
    }

    private func items(before cutoff: Date) -> [RateLimitReset] {
        for case .resets(let resets) in records.reversed() where resets.at < cutoff { return resets.items }
        return []
    }

    private func knowsResets(before cutoff: Date) -> Bool {
        records.contains { if case .resets(let resets) = $0 { resets.at < cutoff } else { false } }
    }
}

private extension PacePlanner.Input {
    func sharesWindow(of id: PacePlanner.LimitID, with other: Self) -> Bool {
        guard let limit = limits[id], let otherLimit = other.limits[id] else { return false }
        return limit.window.isSame(as: otherLimit.window)
    }
}

private extension RateLimitReset.Kind {
    /// `nil` plans nothing: it isn't known what the reset clears.
    var planned: PacePlanner.ResetKind? {
        switch self {
        case .weekly: .weekly
        case .fable: .fableOnly
        case .codexCredit: .codexCredit
        case .unknown: nil
        }
    }
}
