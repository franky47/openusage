import Foundation

/// A typed read of the usage body's `cedar_ember` block (Anthropic's one-off usage-limit reset grants).
/// Both the Rate Limit Resets row and the claim read this one model.
struct ClaudeResetGrantStatus: Equatable, Sendable {
    struct Grant: Equatable, Sendable {
        var id: String
        var resetsTotal: Int
        var resetsLeft: Int
        var endsAt: Date?
        var clears: [String]
        /// `clears` exactly as Anthropic sent it, for the log.
        var rawClears: String

        /// A Fable-only grant clears `seven_day_overage_included` alone (seen on the `launch-2610-fable` grants).
        var type: RateLimitReset.Kind {
            if clears.contains("seven_day") { return .weekly }
            return clears == ["seven_day_overage_included"] ? .fable : .unknown
        }

        /// One reset per use left. Numbered from the grant's total, so using one keeps the others' IDs.
        var resets: [RateLimitReset] {
            guard let endsAt else { return [] }
            return (0..<resetsLeft).map {
                RateLimitReset(id: "\(id)#\(resetsTotal - resetsLeft + 1 + $0)", expiresAt: endsAt, type: type)
            }
        }

        /// The use a claim spent, from the uses its answer says are left. A stale count here can name an
        /// earlier use than the one Anthropic took.
        func usedResetID(resetsLeft: Double?) -> String? {
            guard let left = resetsLeft.flatMap({ ProviderParse.int($0) }), (0..<resetsTotal).contains(left) else {
                return resets.first?.id
            }
            return "\(id)#\(resetsTotal - left)"
        }
    }

    var eligible: Bool
    var grants: [Grant]
    var nextGrantID: String?
    /// False when Anthropic answered without a reset-grants block: the account holds none.
    var isInProgram = true

    /// Anthropic grants one or two resets at a time. A count far beyond that is malformed, and would
    /// build an expiry list too big to allocate.
    static let maxResetsPerGrant = 1000

    /// `nil` for a block with a malformed grant: like Claude Code, a block we can't fully read is rejected
    /// rather than half-trusted. A missing or `null` block means a plan outside the program.
    static func parse(_ value: Any?) -> ClaudeResetGrantStatus? {
        guard let value, !(value is NSNull) else {
            return ClaudeResetGrantStatus(eligible: false, grants: [], nextGrantID: nil, isInProgram: false)
        }
        guard let object = value as? [String: Any] else {
            AppLog.warn(LogTag.plugin("claude"), "reset grants block is not an object; ignoring the block")
            return nil
        }
        var grants: [Grant] = []
        for entry in object["grants"] as? [Any] ?? [] {
            guard let grant = entry as? [String: Any],
                  let id = grant["id"] as? String, !id.isEmpty,
                  let left = ProviderParse.number(grant["resets_left"]).flatMap({ ProviderParse.int($0.rounded(.down)) }),
                  left <= Self.maxResetsPerGrant
            else {
                AppLog.warn(LogTag.plugin("claude"), "reset grants block has a malformed grant; ignoring the block")
                return nil
            }
            let resetsLeft = max(0, left)
            let total = ProviderParse.number(grant["resets_total"]).flatMap { ProviderParse.int($0) }
            grants.append(Grant(
                id: id,
                resetsTotal: max(resetsLeft, total ?? resetsLeft),
                resetsLeft: resetsLeft,
                endsAt: ClaudeUsageMapper.resetDate(grant["ends_at"]),
                clears: grant["clears"] as? [String] ?? [],
                rawClears: rawJSON(grant["clears"])
            ))
        }
        let nextGrantID = (object["next_grant_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ClaudeResetGrantStatus(
            eligible: object["eligible"] as? Bool == true,
            grants: grants,
            nextGrantID: nextGrantID
        )
    }

    /// The grant a claim would spend: Anthropic names it in `next_grant_id`, and an ineligible account
    /// can't claim at all.
    var claimableGrantID: String? {
        guard eligible, let nextGrantID, grants.contains(where: { $0.id == nextGrantID && $0.resetsLeft > 0 }) else {
            return nil
        }
        return nextGrantID
    }

    /// The one reset a claim spends: the first one left in the claimable grant.
    var claimableResetID: String? {
        guard let id = claimableGrantID else { return nil }
        return grants.first { $0.id == id }?.resets.first?.id
    }

    private static func rawJSON(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) else {
            return "missing"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The confirm card's line, built from what the next grant refills.
    var confirmDetail: String? {
        guard let id = claimableGrantID, let grant = grants.first(where: { $0.id == id }) else { return nil }
        let names = grant.clears.compactMap { window -> String? in
            switch window {
            case "five_hour": "session"
            case "seven_day": "weekly"
            case "seven_day_overage_included": "Fable"
            default: nil
            }
        }
        guard !names.isEmpty else { return nil }
        let list = names.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return "Refills your \(list) \(names.count == 1 ? "limit" : "limits") now. This can't be undone."
    }

    /// The row reads "N available" and each remaining reset with a deadline rides along in `resets` for
    /// the resets popover. Grants past their deadline or with none left are skipped, and an ineligible
    /// account reads "0 available". Paused grants still count: they are owned, just not usable this instant.
    /// `nil` outside the program.
    func line(now: Date) -> MetricLine? {
        guard isInProgram else { return nil }
        var count = 0
        var resets: [RateLimitReset] = []
        if eligible {
            for grant in grants where grant.resetsLeft >= 1 {
                if let endsAt = grant.endsAt, endsAt <= now { continue }
                count += grant.resetsLeft
                resets += grant.resets
            }
        }
        return .values(
            label: "Rate Limit Resets",
            values: [MetricValue(number: Double(count), kind: .count, label: "available")],
            resets: resets.soonestFirst()
        )
    }
}
