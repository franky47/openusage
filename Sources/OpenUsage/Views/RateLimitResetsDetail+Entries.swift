import SwiftUI

extension RateLimitResetsDetail {
    /// What the body renders, resolved once from the count and expiry list so the "empty vs. count-only
    /// vs. timeline" choice is unit-testable and can't drift between the view and its tests.
    enum Content: Equatable {
        case timeline([Entry])
        case unknownExpiries(count: Int)
        case empty
    }

    /// Empty `resets` is ambiguous: a genuinely empty balance (`count == 0`) shows the empty state,
    /// but a positive `count` with no resets means the dedicated expiry fetch was unavailable and the
    /// row fell back to the usage-body count — show that count rather than "no resets".
    static func content(count: Int, resets: [RateLimitReset], now: Date = Date()) -> Content {
        let entries = entries(from: resets, now: now)
        if !entries.isEmpty { return .timeline(entries) }
        if count > 0 { return .unknownExpiries(count: count) }
        return .empty
    }

    /// One timeline node's display strings, derived from a credit's expiry instant. Pure and static so
    /// the phrasing is unit-testable without a view.
    struct Entry: Identifiable, Equatable {
        let reset: RateLimitReset
        let number: Int      // 1-based reset number (soonest first), shown inside the dot
        let severity: WidgetData.MeterSeverity
        let time: String       // exact expiry, e.g. "Jul 12 at 5:30 PM"; "Expiring soon" when imminent
        let countdown: String? // "12d 18h"; nil when imminent (no useful countdown to show)

        var id: RateLimitReset.ID { reset.id }
        var typeLabel: String? { RateLimitResetsDetail.typeLabel(reset.type) }

        var accessibilityLabel: String {
            "\(typeLabel.map { "\($0) reset" } ?? "Reset") \(number), \(time)" + (countdown.map { ", expires in \($0)" } ?? "")
        }
    }

    static func typeLabel(_ type: RateLimitReset.Kind) -> String? {
        switch type {
        case .weekly: "Weekly"
        case .fable: "Fable"
        case .codexCredit, .unknown: nil
        }
    }

    /// Build the timeline entries: sort soonest-first, number from 1, and pair
    /// each exact expiry time with its countdown. A past-due or ≤5-minute expiry can't print a useful
    /// exact time or countdown, so it reads "Expiring soon" with no trailing countdown. Imminence keys
    /// off the *relative* window — `Formatters.whenLabel(.relative)` collapses to `soon` at ≤5 minutes,
    /// while `.absolute` only collapses once past-due — so both formats agree instead of the exact time
    /// printing a wall-clock while the countdown reads "soon".
    static func entries(from resets: [RateLimitReset], now: Date = Date()) -> [Entry] {
        resets.soonestFirst().enumerated().map { index, reset in
            let date = reset.expiresAt
            let relative = Formatters.whenLabel(at: date, mode: .relative, now: now)
            let absolute = Formatters.whenLabel(at: date, mode: .absolute, now: now)
            let imminent = (relative == nil || relative == Formatters.imminent)
            return Entry(
                reset: reset,
                number: index + 1,
                severity: WidgetData.expirySeverity(secondsRemaining: date.timeIntervalSince(now)),
                time: (imminent || absolute == nil) ? "Expiring soon" : absolute!,
                countdown: imminent ? nil : relative
            )
        }
    }
}
