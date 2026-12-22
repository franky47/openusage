import Foundation

/// One banked rate-limit reset the account holds: a single use of a Claude reset grant, or a Codex
/// reset credit.
struct RateLimitReset: Hashable, Sendable, Codable, Identifiable {
    enum Kind: String, Hashable, Sendable, Codable {
        case weekly
        case fable
        case codexCredit
        case unknown
    }

    /// `<grant id>#<n>` for Claude, the credit ID for Codex. A Codex credit without an ID gets a
    /// placeholder and the type `unknown`, so it can't be claimed.
    let id: String
    let expiresAt: Date
    let type: Kind
}

extension [RateLimitReset] {
    func soonestFirst() -> [RateLimitReset] {
        sorted { ($0.expiresAt, $0.id) < ($1.expiresAt, $1.id) }
    }
}
