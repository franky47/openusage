import Foundation
import Observation

/// User preferences for quota notifications: the three pace milestones and "Use Your Reset" (no master
/// switch — turn all four off to silence). All default OFF; the app requests notification authorization the
/// first time a trigger is turned on, so a fresh install stays quiet until the user opts in.
///
/// Persisted in `UserDefaults` (each key independently, with an unset key defaulting to `false`).
/// `@Observable` lets the Settings toggles and `WidgetDataStore` evaluation read live values.
@MainActor
@Observable
final class NotificationSettingsStore {
    private let defaults: UserDefaults

    private static let underTenKey = "openusage.notifications.underTenPercent"
    private static let healthyToCloseKey = "openusage.notifications.healthyToClose"
    private static let closeToRunningOutKey = "openusage.notifications.closeToRunningOut"
    private static let useYourResetKey = "openusage.notifications.useYourReset"

    /// Alert the first time a metric drops under 10% remaining for the period.
    var underTenPercent: Bool {
        didSet { defaults.set(underTenPercent, forKey: Self.underTenKey) }
    }

    /// Alert when pace worsens from healthy (blue) to close-to-limit (yellow).
    var healthyToClose: Bool {
        didSet { defaults.set(healthyToClose, forKey: Self.healthyToCloseKey) }
    }

    /// Alert when pace worsens from close-to-limit (yellow) to running-out (red).
    var closeToRunningOut: Bool {
        didSet { defaults.set(closeToRunningOut, forKey: Self.closeToRunningOutKey) }
    }

    /// Alert when it is time to use a banked reset that the pace line plans for.
    var useYourReset: Bool {
        didSet { defaults.set(useYourReset, forKey: Self.useYourResetKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.underTenPercent = defaults.bool(forKey: Self.underTenKey, default: false)
        self.healthyToClose = defaults.bool(forKey: Self.healthyToCloseKey, default: false)
        self.closeToRunningOut = defaults.bool(forKey: Self.closeToRunningOutKey, default: false)
        self.useYourReset = defaults.bool(forKey: Self.useYourResetKey, default: false)
    }

    /// The per-milestone toggles as the pure logic consumes them.
    var toggles: PaceNotificationToggles {
        PaceNotificationToggles(
            underTenPercent: underTenPercent,
            healthyToClose: healthyToClose,
            closeToRunningOut: closeToRunningOut
        )
    }

    /// True when at least one trigger is on — used to decide whether to request authorization (when the
    /// first trigger is turned on) and whether the Settings permission notice should show. Turning all
    /// four off silences everything.
    var anyEnabled: Bool { underTenPercent || healthyToClose || closeToRunningOut || useYourReset }

    /// Restores all four triggers to their default (off) — the Settings "Reset All Settings" path.
    func resetToDefaults() {
        underTenPercent = false
        healthyToClose = false
        closeToRunningOut = false
        useYourReset = false
    }
}
