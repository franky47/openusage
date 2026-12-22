import Foundation

/// One line of the usage history files.
enum UsageHistoryRecord: Hashable, Sendable {
    /// One reading of one limit. `pace` and `plain` are percentages of the window, 0 to 100, and stay
    /// empty for a limit without a window.
    struct Point: Hashable, Sendable, Codable {
        var at: Date
        var cardID: String
        var resource: String
        var used: Double
        var limit: Double
        var resetsAt: Date?
        var windowSeconds: Double?
        var pace: Double?
        var plain: Double?

        private enum CodingKeys: String, CodingKey {
            case at, cardID = "cardId", resource, used, limit, resetsAt, windowSeconds, pace, plain
        }
    }

    /// The banked resets a card holds from this time on.
    struct Resets: Hashable, Sendable, Codable {
        var at: Date
        var cardID: String
        var items: [RateLimitReset]

        private enum CodingKeys: String, CodingKey {
            case at, cardID = "cardId", items
        }
    }

    /// Where the pace line of one limit starts its current slope. `at` can be earlier than the records before
    /// it: a used reset is known only after a refresh.
    struct Anchor: Hashable, Sendable, Codable {
        var at: Date
        var cardID: String
        var resource: String
        var value: Double
        var used: Double

        private enum CodingKeys: String, CodingKey {
            case at, cardID = "cardId", resource, value, used
        }
    }

    /// `itemID` is empty for a reset used outside OpenUsage. `resources` names the weekly limits it
    /// changed, and is empty until they are known.
    struct ResetUsed: Hashable, Sendable, Codable {
        var at: Date
        var cardID: String
        var itemID: String?
        var resources: [String]

        private enum CodingKeys: String, CodingKey {
            case at, cardID = "cardId", itemID = "itemId", resources
        }
    }

    case point(Point)
    case resets(Resets)
    case anchor(Anchor)
    case resetUsed(ResetUsed)

    var at: Date {
        switch self {
        case .point(let point): point.at
        case .resets(let resets): resets.at
        case .anchor(let anchor): anchor.at
        case .resetUsed(let use): use.at
        }
    }

    var cardID: String {
        switch self {
        case .point(let point): point.cardID
        case .resets(let resets): resets.cardID
        case .anchor(let anchor): anchor.cardID
        case .resetUsed(let use): use.cardID
        }
    }
}

extension [UsageHistoryRecord] {
    /// Adds a record. A use with the card and time of an earlier one completes that one.
    mutating func add(_ record: UsageHistoryRecord) {
        if case .resetUsed(let use) = record, let index = lastIndex(where: {
            guard case .resetUsed(let earlier) = $0 else { return false }
            return earlier.cardID == use.cardID && earlier.at == use.at
        }) {
            self[index] = record
        } else {
            append(record)
        }
    }
}

extension UsageHistoryRecord: Codable {
    private enum CodingKeys: String, CodingKey { case kind }
    private enum Kind: String, Codable { case point, resets, anchor, resetUsed }

    init(from decoder: Decoder) throws {
        switch try decoder.container(keyedBy: CodingKeys.self).decode(Kind.self, forKey: .kind) {
        case .point: self = .point(try Point(from: decoder))
        case .resets: self = .resets(try Resets(from: decoder))
        case .anchor: self = .anchor(try Anchor(from: decoder))
        case .resetUsed: self = .resetUsed(try ResetUsed(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .point(let point):
            try container.encode(Kind.point, forKey: .kind)
            try point.encode(to: encoder)
        case .resets(let resets):
            try container.encode(Kind.resets, forKey: .kind)
            try resets.encode(to: encoder)
        case .anchor(let anchor):
            try container.encode(Kind.anchor, forKey: .kind)
            try anchor.encode(to: encoder)
        case .resetUsed(let use):
            try container.encode(Kind.resetUsed, forKey: .kind)
            try use.encode(to: encoder)
        }
    }
}
