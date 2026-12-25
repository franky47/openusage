import Foundation

/// Which card holds the login Claude Code uses right now, read each time a program posts limits.
/// Posted readings name no account, so they belong to that login. Readings seen before OpenUsage saw it
/// count as another login's. A switch away and back while OpenUsage is closed goes unseen.
@MainActor
final class DefaultLoginWatch {
    private static let lastLoginKey = "localAPI.claudeDefaultLogin"
    private static let changedAtKey = "localAPI.claudeDefaultLoginChangedAt"

    /// Claude card IDs and the account each one reads. Empty when OpenUsage made no card for a named account.
    private let identityKeysByCard: [String: String]
    private let defaults: UserDefaults
    private let observe: () -> DefaultAccountObserver.Outcome
    private let now: () -> Date

    init(
        identityKeysByCard: [String: String],
        defaults: UserDefaults = .standard,
        observe: @escaping () -> DefaultAccountObserver.Outcome = { DefaultAccountObserver().observeClaude() },
        now: @escaping () -> Date = Date.init
    ) {
        self.identityKeysByCard = identityKeysByCard
        self.defaults = defaults
        self.observe = observe
        self.now = now
    }

    /// When OpenUsage first saw the current login at a post. The distant past before any post.
    var changedAt: Date {
        defaults.object(forKey: Self.changedAtKey) as? Date ?? .distantPast
    }

    /// The card of Claude Code's login. `nil` when OpenUsage can't tell: the login can't be read, or
    /// OpenUsage named no Claude account at launch, so its one card follows whoever is signed in.
    func claudeLogin() -> LocalUsageAPI.DefaultLogin? {
        guard case .resolved(let identityKey, _, _) = observe() else { return nil }
        // With no login on record, older readings could be anyone's, so they count as from before.
        if defaults.string(forKey: Self.lastLoginKey) != identityKey {
            defaults.set(now(), forKey: Self.changedAtKey)
        }
        defaults.set(identityKey, forKey: Self.lastLoginKey)
        guard !identityKeysByCard.isEmpty else { return nil }
        return identityKeysByCard.filter { $0.value == identityKey }.keys.sorted().first.map { .card($0) } ?? .noCard
    }

    func droppingReadingsFromAnEarlierLogin(_ request: LocalLimitsPush.Request) -> LocalLimitsPush.Request {
        guard ProviderAccountID.family(of: request.cardID) == "claude" else { return request }
        let changedAt = changedAt
        return .init(
            cardID: request.cardID, source: request.source,
            limits: request.limits.filter { $0.value.observedAt > changedAt }
        )
    }
}
