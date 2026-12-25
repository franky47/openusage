import Foundation

/// Reads and checks a `POST /v1/limits/:id` request, where another program on this Mac posts limits it saw.
/// Pure, like `LocalUsageAPI`; the store applies the readings.
enum LocalLimitsPush {
    static let maxBodyBytes = 64 * 1024
    /// Clocks on one Mac agree; this only absorbs rounding and slow writes.
    private static let maxClockSkew: TimeInterval = 5 * 60

    struct Request: Equatable, Sendable {
        let cardID: String
        let source: String?
        let limits: [String: PushedLimit]
    }

    enum Parsed: Equatable {
        case request(Request)
        case rejected(LocalUsageAPI.Response)
    }

    /// `headers` keys are lowercase.
    static func parse(
        path: String, headers: [String: String], body: Data, state: LocalUsageAPI.State, now: Date
    ) -> Parsed {
        // Browsers send `Origin` with every POST. A web page must never write usage numbers.
        guard headers["origin"] == nil else { return .rejected(LocalUsageAPI.error(403, "forbidden")) }
        let mediaType = headers["content-type"]?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
        guard mediaType?.lowercased() == "application/json" else {
            return .rejected(LocalUsageAPI.error(415, "unsupported_media_type"))
        }
        guard accepts(path: path) else { return .rejected(LocalUsageAPI.error(404, "not_found")) }
        let segments = segments(of: path)
        let cardIDs = state.matchingCardIDs(for: segments[2])
        guard !cardIDs.isEmpty else { return .rejected(LocalUsageAPI.error(404, "provider_not_found")) }
        guard state.defaultLogins[segments[2]] != .noCard else {
            return .rejected(LocalUsageAPI.error(409, "unknown_login"))
        }
        guard let cardID = card(for: segments[2], among: cardIDs, state: state) else {
            return .rejected(LocalUsageAPI.error(409, "ambiguous_provider"))
        }

        guard let wire = try? JSONDecoder().decode(WireBody.self, from: body), !wire.resources.isEmpty else {
            return .rejected(invalidBody)
        }
        let pushable = Set(PushedLimit.targets(in: state.limitDescriptors[cardID] ?? []).map(\.key))
        guard wire.resources.keys.allSatisfy(pushable.contains) else {
            return .rejected(LocalUsageAPI.error(400, "unknown_resource"))
        }
        var limits: [String: PushedLimit] = [:]
        for (key, resource) in wire.resources {
            guard let limit = resource.limit(receivedAt: now) else {
                return .rejected(invalidBody)
            }
            limits[key] = limit
        }
        return .request(Request(cardID: cardID, source: wire.source, limits: limits))
    }

    /// A write must land on one card. A family ID names the card of the login in its default home, the one
    /// the family's own tools use, since the bare `claude` card can belong to an earlier login.
    private static func card(for token: String, among cardIDs: [String], state: LocalUsageAPI.State) -> String? {
        switch state.defaultLogins[token] {
        case .card(let id)?: cardIDs.contains(id) ? id : nil
        case .noCard?, nil: cardIDs.count == 1 ? cardIDs.first : nil
        }
    }

    /// Whether `path` is `/v1/limits/:id`, the one route that takes a POST.
    static func accepts(path: String) -> Bool {
        let segments = segments(of: path)
        return segments.count == 3 && segments[0] == "v1" && segments[1] == "limits"
    }

    private static func segments(of path: String) -> [String] {
        path.split(separator: "?", omittingEmptySubsequences: false).first?.split(separator: "/").map(String.init) ?? []
    }

    /// `ignored` lists what OpenUsage already shows newer, or has no row for.
    static func response(requested: Set<String>, applied: Set<String>) -> LocalUsageAPI.Response {
        let reply = WireReply(applied: applied.sorted(), ignored: requested.subtracting(applied).sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return LocalUsageAPI.Response(status: 200, body: try? encoder.encode(reply))
    }

    static let noSnapshot = LocalUsageAPI.error(409, "no_snapshot")
    static let bodyTooLarge = LocalUsageAPI.error(413, "body_too_large")
    private static let invalidBody = LocalUsageAPI.error(400, "invalid_body")

    private struct WireBody: Decodable {
        let source: String?
        let resources: [String: WireResource]
    }

    private struct WireResource: Decodable {
        let used: Double
        let limit: Double
        let resetsAt: String?
        let windowSeconds: Int?
        let observedAt: String

        /// A reading from a little ahead counts as seen now, so it can't outrank a live reading that follows.
        func limit(receivedAt now: Date) -> PushedLimit? {
            guard used.isFinite, used >= 0, limit.isFinite, limit > 0, (windowSeconds ?? 1) > 0,
                  let observed = OpenUsageISO8601.date(from: observedAt),
                  observed <= now.addingTimeInterval(maxClockSkew)
            else { return nil }
            var resets: Date?
            if let resetsAt {
                guard let date = OpenUsageISO8601.date(from: resetsAt) else { return nil }
                resets = date
            }
            return PushedLimit(
                used: used, limit: limit, resetsAt: resets, windowSeconds: windowSeconds, observedAt: min(observed, now)
            )
        }
    }

    private struct WireReply: Encodable {
        let applied: [String]
        let ignored: [String]
    }
}
