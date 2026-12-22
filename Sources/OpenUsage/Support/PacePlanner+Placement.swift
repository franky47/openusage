import Foundation

/// Which window a reset goes into (R5) and its target time there (R2).
extension PacePlanner {
    static let awakeStartHour = 8
    static let awakeEndHour = 22
    static let expiryMargin: TimeInterval = 30 * 60
    /// A Codex credit used later than this before its window ends gains nothing.
    static let creditWindowEndMargin: TimeInterval = 30 * 60
    /// Climbs closer than this are a tie. It must be well above what a one-second window end change does.
    private static let tieMargin = 1e-3

    /// One window of one limit, and the point its line starts from.
    struct Stage {
        let window: Window
        let anchor: Anchor

        init(window: Window, anchor: Anchor) {
            self.window = window
            self.anchor = anchor
        }

        init(windowStart: Date, period: TimeInterval) {
            window = Window(resetsAt: windowStart.addingTimeInterval(period), period: period)
            anchor = Anchor(time: windowStart, value: 0, used: 0)
        }

        var next: Stage { Stage(windowStart: window.resetsAt, period: window.period) }
    }

    struct Placement {
        let item: ResetItem
        let target: Date

        var plannedReset: PlannedReset { PlannedReset(itemID: item.id, target: target) }

        func applies(to limit: LimitID, in stages: [LimitID: Stage]) -> Bool {
            guard let stage = stages[limit], let lead = stages[item.kind.leadLimit] else { return false }
            return stage.window.isSame(as: lead.window) && target > stage.anchor.time
        }
    }

    private struct Candidate {
        let windowIndex: Int
        let target: Date
        let climbRate: Double
    }

    /// Every kind of reset clears the lead limit of its card's other kinds, so one set of taken windows is
    /// enough for all limits.
    static func firstWindowPlacement(
        of resets: [ResetItem], in stages: [LimitID: Stage], isFirstWindowTaken: Bool, calendar: Calendar
    ) -> Placement? {
        var taken: Set<Int> = isFirstWindowTaken ? [0] : []
        var creditTargets: [Int: Date] = [:]
        for item in resets.sorted(by: expiresFirst) {
            guard let stage = stages[item.kind.leadLimit] else { continue }
            let windows = windows(from: stage, until: item.expiresAt, creditTargets: creditTargets)
            let expiryIndex = windows.count - 1
            let earlierIndex = (0..<expiryIndex).last { !taken.contains($0) }
            let inExpiryWindow = taken.contains(expiryIndex)
                ? nil : candidate(for: item, in: windows, at: expiryIndex, calendar: calendar)
            let inEarlierWindow = earlierIndex.flatMap {
                candidate(for: item, in: windows, at: $0, calendar: calendar)
            }
            let choice = item.kind == .codexCredit
                ? inExpiryWindow ?? inEarlierWindow
                : slowerClimb(later: inExpiryWindow, earlier: inEarlierWindow)
            guard let choice else { continue }
            if choice.windowIndex == 0 {
                let equals = resets.filter { $0.expiresAt == item.expiresAt && $0.kind == item.kind }
                return Placement(item: equals.min { $0.id < $1.id } ?? item, target: choice.target)
            }
            taken.insert(choice.windowIndex)
            if item.kind == .codexCredit { creditTargets[choice.windowIndex] = choice.target }
        }
        return nil
    }

    /// The last one is the window that `expiry` falls in. A Codex credit's target ends its window.
    private static func windows(from first: Stage, until expiry: Date, creditTargets: [Int: Date]) -> [Stage] {
        var windows = [first]
        while true {
            let index = windows.count - 1
            let next = creditTargets[index].map { Stage(windowStart: $0, period: first.window.period) }
                ?? windows[index].next
            guard next.window.start <= expiry else { return windows }
            windows.append(next)
        }
    }

    /// With equal expiries, the lowest ID goes last, because the last one gets the earliest window.
    private static func expiresFirst(_ lhs: ResetItem, _ rhs: ResetItem) -> Bool {
        lhs.expiresAt == rhs.expiresAt ? lhs.id > rhs.id : lhs.expiresAt < rhs.expiresAt
    }

    private static func slowerClimb(later: Candidate?, earlier: Candidate?) -> Candidate? {
        guard let later, let earlier else { return later ?? earlier }
        return earlier.climbRate < later.climbRate * (1 - tieMargin) ? earlier : later
    }

    private static func candidate(
        for item: ResetItem, in windows: [Stage], at windowIndex: Int, calendar: Calendar
    ) -> Candidate? {
        let stage = windows[windowIndex]
        let latest = min(item.expiresAt.addingTimeInterval(-expiryMargin), item.kind.deadline(in: stage))
        guard let target = latestAwakeInstant(notAfter: latest, calendar: calendar),
              target > stage.anchor.time, item.kind.isWorthUsing(at: target, in: stage) else { return nil }
        let climbRate = (100 - stage.anchor.value) / target.timeIntervalSince(stage.anchor.time)
        return Candidate(windowIndex: windowIndex, target: target, climbRate: climbRate)
    }

    /// A time just before the awake start stays, or a one-second window end change would move it by a night.
    private static func latestAwakeInstant(notAfter latest: Date, calendar: Calendar) -> Date? {
        guard let wake = calendar.date(bySettingHour: awakeStartHour, minute: 0, second: 0, of: latest),
              let sleep = calendar.date(bySettingHour: awakeEndHour, minute: 0, second: 0, of: latest),
              let dayBefore = calendar.date(byAdding: .day, value: -1, to: latest),
              let sleepBefore = calendar.date(bySettingHour: awakeEndHour, minute: 0, second: 0, of: dayBefore)
        else { return nil }
        return latest < wake.addingTimeInterval(-windowTolerance) ? sleepBefore : min(latest, sleep)
    }
}

extension PacePlanner.ResetKind {
    /// The limit whose line sets the target for the whole card.
    var leadLimit: PacePlanner.LimitID {
        switch self {
        case .weekly, .codexCredit: .weekly
        case .fableOnly: .fable
        }
    }

    func isWorthUsing(at target: Date, in stage: PacePlanner.Stage) -> Bool {
        self != .codexCredit
            || target <= stage.window.resetsAt.addingTimeInterval(-PacePlanner.creditWindowEndMargin)
    }

    /// For Claude, the point where the quota before the reset and the one after it get the same speed.
    func deadline(in stage: PacePlanner.Stage) -> Date {
        switch self {
        case .codexCredit:
            return stage.window.resetsAt
        case .weekly, .fableOnly:
            let left = 100 - stage.anchor.value
            let remaining = stage.window.resetsAt.timeIntervalSince(stage.anchor.time)
            return stage.anchor.time.addingTimeInterval(left / (left + 100) * remaining)
        }
    }
}
