import Foundation

/// `/v1/history/:id`: the usage history of the matched cards, and the pace line of each of their limits.
enum LocalHistoryAPI {
    static let schema = "openusage.history.v1"

    /// `since` defaults to the start of each card's previous window.
    static func encode(cardIDs: [String], since: Date?, state: LocalUsageAPI.State) -> Data {
        let recordsByCard = Dictionary(grouping: state.history, by: \.cardID)
        let oldest = state.generatedAt.addingTimeInterval(-UsageHistoryStore.memoryWindow)
        var cards: [String: WireCard] = [:]
        for cardID in cardIDs {
            let records = recordsByCard[cardID] ?? []
            let points = state.snapshots[cardID].map {
                UsageHistoryRecord.Point.all(
                    in: $0, descriptors: state.limitDescriptors[cardID] ?? [], at: $0.refreshedAt
                )
            } ?? []
            guard !records.isEmpty || !points.isEmpty else { continue }
            let start = max(since ?? previousWindowStart(points: points, records: records) ?? oldest, oldest)
            cards[cardID] = WireCard(
                since: start,
                records: records.filter { $0.at >= start },
                lines: lines(for: points, input: state.paceInputs?[cardID], at: state.generatedAt)
            )
        }
        return encode(WireEnvelope(schema: schema, generatedAt: state.generatedAt, cards: cards))
    }

    /// The previous window of the card's longest limit.
    private static func previousWindowStart(
        points: [UsageHistoryRecord.Point], records: [UsageHistoryRecord]
    ) -> Date? {
        var windows = points.compactMap(\.window)
        if windows.isEmpty {
            windows = records.compactMap { if case .point(let point) = $0 { point.window } else { nil } }
        }
        return windows.max { ($0.period, $0.resetsAt) < ($1.period, $1.resetsAt) }
            .map { $0.start.addingTimeInterval(-$0.period) }
    }

    private static func lines(
        for points: [UsageHistoryRecord.Point], input: PacePlanner.Input?, at now: Date
    ) -> [String: [WirePoint]] {
        points.reduce(into: [:]) { lines, point in
            guard !point.isUnstarted, let window = point.window,
                  let plan = input?.plan(for: point.resource, window: window, at: now)
                    ?? PacePlanner.LimitPlan(plainWindow: window, at: now) else { return }
            lines[point.resource] = plan.line.points.map { WirePoint(at: $0.time, value: $0.value) }
        }
    }

    private static func encode(_ envelope: WireEnvelope) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(OpenUsageISO8601.string(from: date))
        }
        do {
            return try encoder.encode(envelope)
        } catch {
            AppLog.error(.localAPI, "history not encoded: \(error.localizedDescription)")
            return Data(#"{"cards":{},"schema":"openusage.history.v1"}"#.utf8)
        }
    }

    private struct WireEnvelope: Encodable {
        let schema: String
        let generatedAt: Date
        let cards: [String: WireCard]
    }

    private struct WireCard: Encodable {
        let since: Date
        let records: [UsageHistoryRecord]
        let lines: [String: [WirePoint]]
    }

    private struct WirePoint: Encodable {
        let at: Date
        let value: Double
    }
}
