import Foundation

/// Sends the "Use Your Reset" alerts and remembers which ones were delivered. Unlike the pace milestones
/// of `QuotaNotificationEvaluator`, that memory survives a restart.
@MainActor
final class ResetAlertEvaluator {
    private static let storageKey = "openusage.notifications.deliveredResetAlerts"

    private let defaults: UserDefaults
    private(set) var delivered: [DeliveredResetAlert] {
        didSet { if delivered != oldValue { save() } }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        delivered = Self.load(from: defaults)
    }

    /// An alert that couldn't be delivered is tried again on the next pass.
    func evaluate(
        cards: [ResetAlert.Card],
        now: Date,
        cardName: @MainActor (String) -> String,
        post: @MainActor (String, String, String, String) async -> Bool
    ) async {
        delivered = delivered.current(cards: cards, now: now)
        for card in cards {
            guard let alert = ResetAlert.due(for: card, delivered: delivered, now: now) else { continue }
            let subtitle = "\(cardName(card.cardID)) \(alert.limit.rawValue.capitalized)"
            AppLog.debug(.notifications, "decision \(card.cardID).useYourReset: \(alert.trigger) limit=\(alert.limit.rawValue)")
            guard await post("\(card.cardID).useYourReset", ResetAlert.title, subtitle, alert.body(now: now)) else {
                continue
            }
            delivered.append(.init(cardID: card.cardID, itemID: alert.reset.id, expiresAt: alert.reset.expiresAt))
        }
    }

    private static func load(from defaults: UserDefaults) -> [DeliveredResetAlert] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        do {
            return try JSONDecoder().decode([DeliveredResetAlert].self, from: data)
        } catch {
            AppLog.error(.notifications, "delivered reset alerts not read, they may repeat: \(error.localizedDescription)")
            return []
        }
    }

    private func save() {
        do {
            defaults.set(try JSONEncoder().encode(delivered), forKey: Self.storageKey)
        } catch {
            AppLog.error(.notifications, "delivered reset alerts not saved: \(error.localizedDescription)")
        }
    }
}
