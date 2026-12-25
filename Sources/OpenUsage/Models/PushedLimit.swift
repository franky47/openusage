import Foundation

/// A limit reading that another program on this Mac saw and posted to `POST /v1/limits/:id`.
struct PushedLimit: Hashable, Sendable {
    var used: Double
    let limit: Double
    let resetsAt: Date?
    var windowSeconds: Int?
    let observedAt: Date

    /// A limit a program may post: a consumption limit read from a progress row.
    struct Target: Equatable {
        let key: String
        let label: String
        let unit: String
    }

    static func targets(in descriptors: [WidgetDescriptor]) -> [Target] {
        descriptors.flatMap { descriptor in
            descriptor.limitResources
                .filter { $0.kind == .consumption && $0.source == .progress }
                .map { Target(key: $0.key, label: descriptor.metricLabel, unit: $0.unit) }
        }
    }

    /// Claude's replies report up to a point less than its usage endpoint, so a fall that small is not real.
    func ignoringRoundingFall(from shown: MetricLine?) -> PushedLimit {
        guard case .progress(_, let shownUsed, let shownLimit, .percent, let shownResetsAt, _, _) = shown,
              shownLimit == limit, shownUsed > used, (shownUsed - used).rounded() <= 1,
              !isInAnotherWindow(than: shownResetsAt)
        else { return self }
        var steady = self
        steady.used = shownUsed
        return steady
    }

    private func isInAnotherWindow(than shownResetsAt: Date?) -> Bool {
        guard let resetsAt, let shownResetsAt else { return false }
        return abs(resetsAt.timeIntervalSince(shownResetsAt)) >= PacePlanner.windowTolerance
    }

    /// The row this reading shows as. A row the provider didn't send can only be made for a percent limit.
    func line(replacing line: MetricLine?, target: Target) -> MetricLine? {
        let period = windowSeconds.map { $0 * 1_000 }
        switch line {
        case .progress(let label, _, _, let format, let oldResetsAt, let oldPeriod, let color):
            return .progress(
                label: label, used: used, limit: limit, format: format,
                resetsAt: resetsAt ?? oldResetsAt, periodDurationMs: period ?? oldPeriod, colorHex: color
            )
        case nil where target.unit == "percent":
            return .progress(
                label: target.label, used: used, limit: limit, format: .percent,
                resetsAt: resetsAt, periodDurationMs: period
            )
        default:
            return nil
        }
    }
}

/// The newest pushed reading of each limit, by card. Kept in memory only: the program posts again.
struct PushedLimits {
    private var byCard: [String: [String: PushedLimit]] = [:]

    func limits(cardID: String) -> [String: PushedLimit] {
        byCard[cardID] ?? [:]
    }

    /// Keeps each limit that is newer than the one held. Returns the keys it kept.
    mutating func keep(_ limits: [String: PushedLimit], cardID: String) -> Set<String> {
        var held = byCard[cardID] ?? [:]
        let newer = limits.filter { key, limit in limit.observedAt > held[key]?.observedAt ?? .distantPast }
        held.merge(newer) { _, new in new }
        byCard[cardID] = held
        return Set(newer.keys)
    }

    /// A provider reading at `date` supersedes everything pushed before it.
    mutating func forget(before date: Date, cardID: String) {
        byCard[cardID] = byCard[cardID]?.filter { $0.value.observedAt > date }
    }
}

extension ProviderSnapshot {
    /// Puts each pushed limit that is newer than the snapshot's own reading onto its row.
    /// - A limit whose window has reset by `now` is left out.
    /// - Missing rows are added only when the snapshot has no limit rows at all, like a rate-limited badge:
    ///   otherwise a missing row means the account has no such limit.
    /// - The snapshot counts as read at the push only when every limit row on it came from a push.
    func applying(
        _ pushed: [String: PushedLimit], descriptors: [WidgetDescriptor], now: Date
    ) -> (snapshot: ProviderSnapshot, applied: Set<String>) {
        let targets = PushedLimit.targets(in: descriptors)
        let mayAddRows = !lines.contains { line in targets.contains { $0.label == line.label } }
        var result = self
        var applied: Set<String> = []
        var keepsOwnRows = false
        for target in targets {
            let index = lines.firstIndex { $0.label == target.label }
            guard let limit = pushed[target.key], limit.observedAt > limitsReadAt,
                  limit.resetsAt.map({ $0 > now }) ?? true, index != nil || mayAddRows,
                  let line = limit.line(replacing: index.map { lines[$0] }, target: target)
            else {
                keepsOwnRows = keepsOwnRows || index != nil
                continue
            }
            if let index { result.lines[index] = line } else { result.lines.append(line) }
            applied.insert(target.key)
        }
        guard let oldest = applied.compactMap({ pushed[$0]?.observedAt }).min() else { return (self, []) }
        if !keepsOwnRows {
            result.limitsAreHeld = false
            result.limitsObservedAt = oldest
        }
        return (result, applied)
    }
}
