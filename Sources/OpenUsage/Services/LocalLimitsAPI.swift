import Foundation

/// Machine-facing limits serializer shared by the one-shot CLI and local HTTP API.
/// Provider refresh/mapping remains the single source of truth; this edge only selects scalar resources
/// explicitly declared on `WidgetDescriptor` and gives them stable public names.
enum LocalLimitsAPI {
    static let schema = "openusage.limits.v1"

    static func encode(providerIDs: [String], state: LocalUsageAPI.State) -> Data {
        var providers: [String: WireProvider] = [:]
        let recordsByCard = Dictionary(grouping: state.history, by: \.cardID)
        for providerID in providerIDs {
            guard let snapshot = state.snapshots[providerID] else { continue }
            let descriptors = state.limitDescriptors[providerID] ?? []
            providers[providerID] = WireProvider(
                snapshot: snapshot,
                descriptors: descriptors,
                generatedAt: state.generatedAt,
                paceInput: state.paceInputs.map { $0[providerID] },
                history: recordsByCard[providerID] ?? []
            )
        }
        let errors = providerIDs.compactMap { providerID in
            state.errors[providerID].map { WireError(providerID: providerID, message: $0) }
        }
        return encode(WireEnvelope(
            schema: schema,
            generatedAt: OpenUsageISO8601.string(from: state.generatedAt),
            providers: providers,
            errors: errors
        ))
    }

    private static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)) ?? Data(#"{"errors":[],"providers":{},"schema":"openusage.limits.v1"}"#.utf8)
    }

    private struct WireEnvelope: Encodable {
        let schema: String
        let generatedAt: String
        let providers: [String: WireProvider]
        let errors: [WireError]
    }

    private struct WireError: Encodable {
        let providerID: String
        let message: String

        enum CodingKeys: String, CodingKey {
            case providerID = "providerId"
            case message
        }
    }

    private struct WireProvider: Encodable {
        let displayName: String
        let plan: String?
        let fetchedAt: String
        let expiresAt: String
        let stale: Bool
        let resources: [String: WireResource]

        init(
            snapshot: ProviderSnapshot, descriptors: [WidgetDescriptor], generatedAt: Date,
            paceInput: PacePlanner.Input??, history: [UsageHistoryRecord]
        ) {
            displayName = snapshot.displayName
            plan = snapshot.plan
            let readAt = snapshot.limitsObservedAt ?? snapshot.refreshedAt
            fetchedAt = OpenUsageISO8601.string(from: readAt)
            let expiry = readAt.addingTimeInterval(RefreshSetting.interval)
            expiresAt = OpenUsageISO8601.string(from: expiry)
            stale = generatedAt >= expiry

            var resources: [String: WireResource] = [:]
            for descriptor in descriptors {
                guard let line = snapshot.line(label: descriptor.metricLabel) else { continue }
                for resource in descriptor.limitResources {
                    if var value = WireResource(resource: resource, line: line) {
                        if let paceInput, resource.kind == .consumption {
                            value.pace = WirePace(
                                resource: resource.key, line: line, input: paceInput,
                                readings: PaceHistoryWindows(resource: resource.key, records: history).readings,
                                at: generatedAt
                            )
                        }
                        resources[resource.key] = value
                    }
                }
            }
            self.resources = resources
        }
    }

    private struct WirePace: Encodable {
        let value: Double
        let plain: Double
        let planned: PacePlanner.PlannedReset?
        let projected: PaceProjection?

        init?(
            resource: String, line: MetricLine, input: PacePlanner.Input?,
            readings: [UsageHistoryRecord.Point], at now: Date
        ) {
            guard let window = PacePlanner.Window(line: line),
                  case .progress(_, let used, let limit, _, _, _, _) = line, limit > 0,
                  let plan = input?.plan(for: resource, window: window, at: now)
                    ?? PacePlanner.LimitPlan(plainWindow: window, at: now) else { return nil }
            value = Self.rounded(plan.pace)
            plain = Self.rounded(plan.plain)
            planned = plan.plannedReset
            projected = PaceProjection(
                readings: readings, used: max(0, used) / limit * 100, window: window, plan: plan, now: now
            )
        }

        private enum CodingKeys: String, CodingKey {
            case value, plain, targetAt, resetID = "resetId", projected
        }

        private struct WireProjection: Encodable {
            let value: Double
            let at: String
            let ratePerDay: Double
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(value, forKey: .value)
            try container.encode(plain, forKey: .plain)
            try container.encode(planned.map { OpenUsageISO8601.string(from: $0.target) }, forKey: .targetAt)
            try container.encode(planned?.itemID, forKey: .resetID)
            try container.encode(projected.map {
                WireProjection(
                    value: Self.rounded($0.end.value), at: OpenUsageISO8601.string(from: $0.end.time),
                    ratePerDay: Self.rounded($0.ratePerDay)
                )
            }, forKey: .projected)
        }

        private static func rounded(_ percent: Double) -> Double { (percent * 10).rounded() / 10 }
    }

    private struct WireReset: Encodable {
        let id: String
        let expiresAt: String
        let type: RateLimitReset.Kind

        init(_ reset: RateLimitReset) {
            id = reset.id
            expiresAt = OpenUsageISO8601.string(from: reset.expiresAt)
            type = reset.type
        }
    }

    private struct WireResource: Encodable {
        let kind: LimitResourceDescriptor.Kind
        var unit: String
        var used: Double?
        var available: Double?
        var limit: Double?
        var remaining: Double?
        var utilization: Double?
        var resetsAt: String?
        var windowSeconds: Double?
        var expiresAt: [String]?
        var items: [WireReset]?
        var estimated: Bool?
        var pace: WirePace?

        init?(resource: LimitResourceDescriptor, line: MetricLine) {
            kind = resource.kind
            unit = Self.progressUnit(line) ?? resource.unit

            switch (resource.source, line) {
            case (.progress, .progress(_, let rawUsed, let rawLimit, _, let reset, let periodMs, _)):
                applyProgress(
                    used: rawUsed, limit: rawLimit, reset: reset, periodMs: periodMs,
                    resource: resource
                )

            case (.progressOrValue(_, _),
                  .progress(_, let rawUsed, let rawLimit, _, let reset, let periodMs, _)):
                applyProgress(
                    used: rawUsed, limit: rawLimit, reset: reset, periodMs: periodMs,
                    resource: resource
                )

            case (.value(let expectedKind, let expectedLabel),
                  .values(_, let values, _, let resets, _, _)),
                 (.progressOrValue(let expectedKind, let expectedLabel),
                  .values(_, let values, _, let resets, _, _)):
                guard let metric = values.first(where: { value in
                    value.kind == expectedKind && (expectedLabel == nil || value.label == expectedLabel)
                }) else { return nil }
                unit = metric.currencyCode?.lowercased() ?? unit
                if resource.kind == .balance {
                    available = metric.number
                } else {
                    used = metric.number
                }
                expiresAt = resets.isEmpty ? nil : resets.map(\.expiresAt).sorted().map(OpenUsageISO8601.string(from:))
                items = resets.isEmpty ? nil : resets.soonestFirst().map(WireReset.init)
                estimated = resource.estimated || metric.estimated ? true : nil

            default:
                return nil
            }
        }

        /// A descriptor names the stable resource and supplies a fallback unit for value rows. Progress
        /// rows carry their actual runtime unit, which can vary by plan (for example Cursor Total Usage
        /// is percent on individual plans and requests on request-based Enterprise plans).
        private static func progressUnit(_ line: MetricLine) -> String? {
            guard case .progress(_, _, _, let format, _, _, _) = line else { return nil }
            switch format {
            case .percent:
                return "percent"
            case .dollars:
                return "usd"
            case .currency(let code):
                return code.lowercased()
            case .count(let suffix):
                return suffix.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            }
        }

        private mutating func applyProgress(
            used rawUsed: Double,
            limit rawLimit: Double,
            reset: Date?,
            periodMs: Int?,
            resource: LimitResourceDescriptor
        ) {
            let boundedLimit = max(0, rawLimit)
            let boundedUsed = max(0, rawUsed)
            used = resource.kind == .consumption ? boundedUsed : nil
            available = resource.kind == .balance ? boundedUsed : nil
            limit = boundedLimit
            remaining = max(0, boundedLimit - boundedUsed)
            utilization = boundedLimit > 0 ? boundedUsed / boundedLimit : nil
            resetsAt = reset.map(OpenUsageISO8601.string(from:))
            windowSeconds = periodMs.map { Double($0) / 1_000 }
            estimated = resource.estimated ? true : nil
        }
    }
}
