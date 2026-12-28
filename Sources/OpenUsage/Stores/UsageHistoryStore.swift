import Foundation
import Observation

/// The history of each card's limits, kept forever on this Mac. Only the menu-bar app writes it.
/// The last 35 days stay in memory for readers.
@MainActor
@Observable
final class UsageHistoryStore {
    nonisolated static let memoryWindow: TimeInterval = 35 * 24 * 60 * 60
    static let maximumPointGap: TimeInterval = 30 * 60
    /// Unchanged resets are written again after this long, so memory always holds them.
    static let maximumResetsGap: TimeInterval = 7 * 24 * 60 * 60

    /// Oldest first.
    @ObservationIgnored private(set) var records: [UsageHistoryRecord] = []
    /// What the pace planner knows about each Claude and Codex card, as of its last refresh. `nil` until
    /// `load()` finishes.
    private(set) var paceInputs: [String: PacePlanner.Input]?
    private let files: UsageHistoryFiles
    private let now: () -> Date
    private let calendar: () -> Calendar
    /// Writes that arrive before `load()` finishes: they need the last stored records to compare with.
    @ObservationIgnored private var waitingForLoad: [() -> Void]? = []

    init(
        directory: URL = UsageHistoryFiles.defaultDirectory(),
        now: @escaping () -> Date = Date.init,
        calendar: @escaping () -> Calendar = { .current }
    ) {
        self.files = UsageHistoryFiles(directory: directory)
        self.now = now
        self.calendar = calendar
    }

    func load() async {
        guard waitingForLoad != nil else { return }
        let files = files
        let cutoff = now().addingTimeInterval(-Self.memoryWindow)
        records = await loadOffMainActor { files.load(since: cutoff) }
        paceInputs = Dictionary(uniqueKeysWithValues: Set(records.map(\.cardID)).compactMap { cardID in
            CardPaceHistory(cardID: cardID, history: records)?.lastPlan(calendar: calendar()).map { (cardID, $0) }
        })
        let waiting = waitingForLoad ?? []
        waitingForLoad = nil
        waiting.forEach { $0() }
    }

    /// Records a successful refresh. A snapshot that repeats earlier limits says nothing new.
    /// `keepingOtherLimits` is for a reading of some limits only, like a push: the pace plan keeps the
    /// last readings of the others.
    func record(_ snapshot: ProviderSnapshot, descriptors: [WidgetDescriptor], keepingOtherLimits: Bool = false) {
        guard !snapshot.limitsAreHeld else { return }
        let at = min(snapshot.limitsObservedAt ?? now(), now())
        whenLoaded { [self] in
            var points = UsageHistoryRecord.Point.all(in: snapshot, descriptors: descriptors, at: at)
            var new: [UsageHistoryRecord] = []
            if let use = detectedResetUse(cardID: snapshot.providerID, points: points, at: at) {
                new.append(.resetUsed(use))
            }
            if let resets = changedResets(in: snapshot, descriptors: descriptors, at: at) {
                new.append(.resets(resets))
            }
            let anchors = planPace(
                cardID: snapshot.providerID, points: &points, new: new, at: at, keepingOtherLimits: keepingOtherLimits
            )
            new += anchors.map(UsageHistoryRecord.anchor)
            new += points.filter(isWorthWriting).map(UsageHistoryRecord.point)
            append(new)
        }
    }

    /// A refresh can notice the use before the claim's answer arrives. The answer then completes that
    /// record instead of adding a second one.
    func recordResetUsed(cardID: String, _ used: SpentReset) {
        let at = now()
        whenLoaded { [self] in
            let known = lastResetUse(cardID: cardID, since: used.sentAt)
                .flatMap { [nil, used.itemID].contains($0.itemID) ? $0 : nil }
            var use = known ?? .init(at: at, cardID: cardID, itemID: nil, resources: [])
            use.itemID = used.itemID
            if !used.resources.isEmpty { use.resources = used.resources }
            if use != known { append([.resetUsed(use)]) }
        }
    }

    /// Fills the points' pace. Returns the anchors that moved.
    private func planPace(
        cardID: String, points: inout [UsageHistoryRecord.Point], new: [UsageHistoryRecord], at: Date,
        keepingOtherLimits: Bool
    ) -> [UsageHistoryRecord.Anchor] {
        guard var history = CardPaceHistory(cardID: cardID, history: records) else { return [] }
        history.add(new)
        let others = keepingOtherLimits
            ? history.lastPoints(before: at).filter { last in !points.contains { $0.resource == last.resource } }
            : []
        let (input, moved) = history.plan(points: points + others, now: at, calendar: calendar())
        paceInputs?[cardID] = input
        let plans = PacePlanner.plan(input)
        for index in points.indices {
            guard let id = PacePlanner.LimitID(rawValue: points[index].resource), let plan = plans[id] else { continue }
            points[index].pace = plan.pace
        }
        return moved
    }

    private func whenLoaded(_ write: @escaping () -> Void) {
        if waitingForLoad == nil { write() } else { waitingForLoad?.append(write) }
    }

    private func append(_ new: [UsageHistoryRecord]) {
        guard !new.isEmpty else { return }
        let last = records.last?.at ?? .distantPast
        new.forEach { records.add($0) }
        if new.contains(where: { $0.at < last }) { records.sort { $0.at < $1.at } }
        let cutoff = now().addingTimeInterval(-Self.memoryWindow)
        if let oldest = records.first, oldest.at < cutoff { records.removeAll { $0.at < cutoff } }
        do {
            try files.append(new)
        } catch {
            AppLog.error(.history, "history not saved: \(error.localizedDescription)")
        }
    }

    private func lastPoint(like point: UsageHistoryRecord.Point) -> UsageHistoryRecord.Point? {
        for case .point(let last) in records.reversed()
        where last.cardID == point.cardID && last.resource == point.resource {
            return last
        }
        return nil
    }

    private func isWorthWriting(_ point: UsageHistoryRecord.Point) -> Bool {
        guard let last = lastPoint(like: point) else { return true }
        return point.used != last.used
            || point.limit != last.limit
            || !(isSameReset(point.resetsAt, last.resetsAt) || point.isUnstarted && last.isUnstarted)
            || point.pace?.rounded() != last.pace?.rounded()
            || point.at.timeIntervalSince(last.at) >= Self.maximumPointGap
    }

    private func changedResets(
        in snapshot: ProviderSnapshot, descriptors: [WidgetDescriptor], at: Date
    ) -> UsageHistoryRecord.Resets? {
        guard let items = heldResets(in: snapshot, descriptors: descriptors) else { return nil }
        if let last = lastResets(cardID: snapshot.providerID), at.timeIntervalSince(last.at) < Self.maximumResetsGap,
           items.map(\.id) == last.items.map(\.id), zip(items, last.items).allSatisfy({
               $0.type == $1.type && isSameReset($0.expiresAt, $1.expiresAt)
           }) { return nil }
        return .init(at: at, cardID: snapshot.providerID, items: items)
    }

    /// `nil` when the provider couldn't say.
    private func heldResets(in snapshot: ProviderSnapshot, descriptors: [WidgetDescriptor]) -> [RateLimitReset]? {
        if snapshot.hasNoResets { return [] }
        guard let label = descriptors.first(where: { $0.sample.showsResetExpiries })?.metricLabel,
              case .values(_, let values, _, let items, _, _)? = snapshot.line(label: label)
        else { return nil }
        // A count without items means the list itself wasn't available, not that the resets are gone.
        return !items.isEmpty || values.first?.number == 0 ? items : nil
    }

    private func lastResets(cardID: String) -> UsageHistoryRecord.Resets? {
        for case .resets(let last) in records.reversed() where last.cardID == cardID { return last }
        return nil
    }

    /// A reset the meters show: one used outside OpenUsage, or a claim that didn't say what it cleared.
    private func detectedResetUse(
        cardID: String, points: [UsageHistoryRecord.Point], at: Date
    ) -> UsageHistoryRecord.ResetUsed? {
        var claim: UsageHistoryRecord.ResetUsed?
        var provesReset = false
        let resources = points.filter { point in
            guard let last = lastPoint(like: point) else { return false }
            // The meter can lag a few minutes behind a claim, so a use shortly before the last point
            // still explains the drop after it.
            let recent = lastResetUse(cardID: cardID, since: last.at.addingTimeInterval(-CardPaceHistory.meterLag))
            if let recent, !recent.resources.isEmpty { return false }
            guard point.showsResetUsed(since: last, minimumDrop: 1) else { return false }
            claim = recent ?? claim
            provesReset = provesReset || recent != nil || point.showsResetUsed(since: last, minimumDrop: 20)
            return true
        }.map(\.resource)
        guard provesReset else { return nil }
        var use = claim ?? .init(at: at, cardID: cardID, itemID: nil, resources: [])
        use.resources = resources
        return use
    }

    private func lastResetUse(cardID: String, since date: Date) -> UsageHistoryRecord.ResetUsed? {
        for case .resetUsed(let use) in records.reversed() where use.cardID == cardID && use.at >= date {
            return use
        }
        return nil
    }
}

/// Claude reports one reset time as both 03:59:59 and 04:00:00.
private func isSameReset(_ first: Date?, _ second: Date?) -> Bool {
    guard let first, let second else { return first == nil && second == nil }
    return abs(first.timeIntervalSince(second)) < 60
}

extension UsageHistoryRecord.Point {
    /// One point per bounded consumption resource that `/v1/limits` exports.
    static func all(in snapshot: ProviderSnapshot, descriptors: [WidgetDescriptor], at: Date) -> [Self] {
        descriptors.flatMap { descriptor -> [Self] in
            guard let line = snapshot.line(label: descriptor.metricLabel),
                  case .progress(_, let used, let limit, _, let resetsAt, let periodMs, _) = line
            else { return [] }
            let plain = PacePlanner.Window(line: line)?.plainValue(at: at)
            return descriptor.limitResources.filter { $0.kind == .consumption }.map {
                Self(
                    at: at, cardID: snapshot.providerID, resource: $0.key,
                    used: max(0, used), limit: max(0, limit),
                    resetsAt: resetsAt, windowSeconds: periodMs.map { Double($0) / 1_000 }, pace: plain, plain: plain
                )
            }
        }
    }

    var window: PacePlanner.Window? {
        guard let resetsAt, let windowSeconds, windowSeconds > 0 else { return nil }
        return .init(resetsAt: resetsAt, period: windowSeconds)
    }

    private var windowStart: Date? { window?.start }

    /// Codex reports a window that didn't start yet as one that starts now, so it moves on each refresh.
    var isUnstarted: Bool {
        used == 0 && windowStart != nil && isSameReset(windowStart, at)
    }

    /// Whether a weekly limit changed the way a banked reset changes it, while its window still ran.
    fileprivate func showsResetUsed(since last: Self, minimumDrop: Double) -> Bool {
        guard let resetsAt, let lastReset = last.resetsAt, let windowStart, let windowSeconds,
              windowSeconds >= Double(MetricPeriod.weekMs) / 1_000
        else { return false }
        let sameWindow = isSameReset(resetsAt, lastReset)
        switch ProviderAccountID.family(of: cardID) {
        case "claude":
            return sameWindow && at < lastReset && last.used - used >= minimumDrop
        case "codex":
            // An unused Codex window moves forward on every refresh, so only a used one can restart.
            // The meter can show the old window for a few minutes after the reset.
            // A window that is older than that belongs to another account.
            return !sameWindow && last.used > 0
                && windowStart >= last.at.addingTimeInterval(-CardPaceHistory.meterLag)
                && windowStart < lastReset.addingTimeInterval(-60)
        default:
            return false
        }
    }
}
