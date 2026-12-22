import Foundation
@testable import OpenUsage

/// A card with a weekly limit, a Fable limit and a resets row.
enum ResetCardFixture {
    static let descriptors: [WidgetDescriptor] = {
        let provider = Provider(id: "claude", displayName: "Claude", icon: .providerMark("claude"))
        return [
            .percent(id: "weekly", provider: provider, title: "Weekly", metricLabel: "Weekly")
                .exportingLimit("weekly", unit: "percent"),
            .percent(id: "fable", provider: provider, title: "Fable", metricLabel: "Fable")
                .exportingLimit("fable", unit: "percent"),
            .percent(id: "session", provider: provider, title: "Session", metricLabel: "Session")
                .exportingLimit("session", unit: "percent"),
            .values(
                id: "resets", provider: provider, title: "Resets", metricLabel: "Resets", traySuffix: "resets",
                showsResetExpiries: true
            ).exportingLimit("rateLimitResets", kind: .balance, unit: "resets", source: .value(kind: .count))
        ]
    }()

    static func snapshot(
        card: String = "claude", weekly: Double, fable: Double? = nil, resetsAt: Date? = nil,
        fableResetsAt: Date? = nil, resets: [RateLimitReset]? = nil, refreshedAt: Date = Date()
    ) -> ProviderSnapshot {
        func line(_ label: String, _ used: Double, resetsAt: Date?) -> MetricLine {
            .progress(
                label: label, used: used, limit: 100, format: .percent,
                resetsAt: resetsAt ?? utc("2026-12-29T04:00:00Z"), periodDurationMs: MetricPeriod.weekMs
            )
        }
        var lines = [line("Weekly", weekly, resetsAt: resetsAt)]
        if let fable { lines.append(line("Fable", fable, resetsAt: fableResetsAt ?? resetsAt)) }
        if let resets {
            lines.append(.values(
                label: "Resets", values: [MetricValue(number: Double(resets.count), kind: .count)], resets: resets
            ))
        }
        return ProviderSnapshot(providerID: card, displayName: card, lines: lines, refreshedAt: refreshedAt)
    }
}
