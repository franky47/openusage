import Foundation

/// The "Use Your Reset" alert of one card: a planned reset that is worth using now.
/// Pure logic (no UserNotifications, no storage).
struct ResetAlert: Equatable, Sendable {
    /// What is known about one Claude or Codex card.
    struct Card: Sendable {
        let cardID: String
        let input: PacePlanner.Input
        /// The resets this card already used.
        let uses: [UsageHistoryRecord.ResetUsed]
    }

    enum Trigger: Equatable, Sendable {
        case limitReached
        case targetPassed
    }

    static let title = "Use Your Reset"

    let reset: PacePlanner.ResetItem
    let trigger: Trigger
    let limit: PacePlanner.LimitID

    /// `nil` when no planned reset needs an alert, or when it already had one.
    static func due(for card: Card, delivered: [DeliveredResetAlert], now: Date) -> ResetAlert? {
        let input = card.input
        let plans = PacePlanner.plan(input, at: now).filter { $0.value.plannedReset != nil }
        guard let planned = plans.values.first?.plannedReset,
              let reset = input.resets.first(where: { $0.id == planned.itemID }),
              !delivered.contains(where: { $0.cardID == card.cardID && $0.itemID == reset.id }),
              !card.mayHaveUsed(reset) else { return nil }

        let limitsLeadFirst = PacePlanner.LimitID.allCases.filter { plans[$0] != nil }
            .sorted { $0 == reset.kind.leadLimit && $1 != reset.kind.leadLimit }
        if let full = limitsLeadFirst.first(where: { input.limits[$0]?.readsFull == true }) {
            return ResetAlert(reset: reset, trigger: .limitReached, limit: full)
        }
        guard now >= planned.target else { return nil }
        return ResetAlert(reset: reset, trigger: .targetPassed, limit: reset.kind.leadLimit)
    }

    func body(
        now: Date, calendar: Calendar = .current, timeFormat: TimeFormatSetting = .current, locale: Locale = .current
    ) -> String {
        let deadline = deadline(now: now, calendar: calendar, timeFormat: timeFormat, locale: locale)
        let family = reset.kind.familyName
        switch trigger {
        case .limitReached:
            return "\(family) \(limit.nameInSentence) is at 100%. Use your \(reset.kind.nameInSentence) before \(deadline)."
        case .targetPassed:
            return "Use your \(family) \(reset.kind.nameInSentence) before \(deadline)."
        }
    }

    /// A weekday names one day only within a week, so a later expiry shows its date.
    private func deadline(now: Date, calendar: Calendar, timeFormat: TimeFormatSetting, locale: Locale) -> String {
        let expiry = reset.expiresAt
        let time = timeFormat.shortTime(expiry, base: locale, timeZone: calendar.timeZone)
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: expiry)
        ).day ?? 0
        let style = Date.FormatStyle(locale: locale, timeZone: calendar.timeZone)
        return days < 7
            ? "\(expiry.formatted(style.weekday(.abbreviated))) \(time)"
            : "\(expiry.formatted(style.month(.abbreviated).day())) at \(time)"
    }
}

/// An alert that was sent. It is kept until its card is read after the reset expired, so a restart, or an expiry
/// that moved while the card was off, doesn't send it again.
struct DeliveredResetAlert: Codable, Equatable, Sendable {
    /// How long an alert is kept after the expiry when its card isn't read again.
    static let maximumAgeAfterExpiry: TimeInterval = 35 * 24 * 60 * 60

    let cardID: String
    let itemID: String
    var expiresAt: Date
}

extension [DeliveredResetAlert] {
    /// Follows a reset whose expiry moved, and drops the ones that expired.
    func current(cards: [ResetAlert.Card], now: Date) -> Self {
        compactMap { alert in
            var alert = alert
            let input = cards.first { $0.cardID == alert.cardID }?.input
            if let held = input?.resets.first(where: { $0.id == alert.itemID }) { alert.expiresAt = held.expiresAt }
            let isGone = input.map { $0.now >= alert.expiresAt } ?? false
            let isTooOld = now > alert.expiresAt.addingTimeInterval(DeliveredResetAlert.maximumAgeAfterExpiry)
            return isGone || isTooOld ? nil : alert
        }
    }
}

extension ResetAlert.Card {
    init(cardID: String, input: PacePlanner.Input, history: [UsageHistoryRecord]) {
        self.init(cardID: cardID, input: input, uses: history.compactMap {
            if case .resetUsed(let use) = $0, use.cardID == cardID { use } else { nil }
        })
    }
}

private extension ResetAlert.Card {
    /// After a use, the plan stays as it was until the meters show it.
    func mayHaveUsed(_ reset: PacePlanner.ResetItem) -> Bool {
        let settled = input.now.addingTimeInterval(-CardPaceHistory.meterLag)
        return uses.contains { $0.itemID == reset.id || $0.at > settled }
    }
}

private extension PacePlanner.Limit {
    /// Rounded like the row's headline.
    var readsFull: Bool { (100 - used).rounded() <= 0 }
}

private extension PacePlanner.LimitID {
    var nameInSentence: String {
        switch self {
        case .weekly: "weekly"
        case .fable: "Fable"
        }
    }
}

private extension PacePlanner.ResetKind {
    var familyName: String {
        switch self {
        case .weekly, .fableOnly: "Claude"
        case .codexCredit: "Codex"
        }
    }

    var nameInSentence: String {
        switch self {
        case .weekly: "weekly reset"
        case .fableOnly: "Fable reset"
        case .codexCredit: "reset credit"
        }
    }
}
