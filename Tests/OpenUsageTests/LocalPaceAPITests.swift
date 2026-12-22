import XCTest
@testable import OpenUsage

/// `pace` and `items` in `/v1/limits`, and the `/v1/history` route.
@MainActor
final class LocalPaceAPITests: XCTestCase {
    private typealias Fixture = PacePlannerFixture

    private let now = utc("2026-12-24T04:00:00Z")
    private let reset = RateLimitReset(id: "g#1", expiresAt: utc("2026-12-25T07:59:00Z"), type: .weekly)

    // MARK: - /v1/limits

    func testLimitsCarryThePlannedPace() throws {
        let weekly = try resource("weekly", in: state())
        let pace = try XCTUnwrap(weekly["pace"] as? [String: Any])

        XCTAssertEqual(weekly["used"] as? Double, 30)
        XCTAssertEqual(pace["value"] as? Double, 63.6)
        XCTAssertEqual(pace["plain"] as? Double, 28.6)
        XCTAssertEqual(pace["targetAt"] as? String, "2026-12-25T07:29:00.000Z")
        XCTAssertEqual(pace["resetId"] as? String, "g#1")
    }

    func testALimitWithoutAPlannedResetHasThePlainPaceAndNullTargets() throws {
        var state = state()
        state.snapshots["claude"]?.lines.append(.progress(
            label: "Session", used: 5, limit: 100, format: .percent,
            resetsAt: now.addingTimeInterval(3_600), periodDurationMs: 5 * 3_600_000
        ))
        let pace = try XCTUnwrap(try resource("session", in: state)["pace"] as? [String: Any])

        XCTAssertEqual(pace["value"] as? Double, 80)
        XCTAssertEqual(pace["plain"] as? Double, 80)
        XCTAssertTrue(pace["targetAt"] is NSNull)
        XCTAssertTrue(pace["resetId"] is NSNull)
    }

    func testThePaceCarriesTheProjectionAtTheRateOfTheLastDay() throws {
        let pace = try XCTUnwrap(try resource("weekly", in: state())["pace"] as? [String: Any])
        let projected = try XCTUnwrap(pace["projected"] as? [String: Any])

        XCTAssertEqual(projected["value"] as? Double, 52.9)
        XCTAssertEqual(projected["at"] as? String, "2026-12-25T07:29:00.000Z")
        XCTAssertEqual(projected["ratePerDay"] as? Double, 20)
    }

    func testTheProjectionIsNullWithoutEnoughHistory() throws {
        var state = state()
        state.history = []
        let pace = try XCTUnwrap(try resource("weekly", in: state)["pace"] as? [String: Any])

        XCTAssertTrue(pace["projected"] is NSNull)
    }

    func testNoPaceAfterTheWindowEndsOrWithoutHistory() throws {
        var ended = state()
        ended.generatedAt = utc("2026-12-29T04:00:00Z")
        XCTAssertNil(try resource("weekly", in: ended)["pace"])

        var withoutHistory = state()
        withoutHistory.paceInputs = nil
        XCTAssertNil(try resource("weekly", in: withoutHistory)["pace"])
    }

    func testResetItemsStandNextToTheirExpiries() throws {
        let resets = try resource("rateLimitResets", in: state())

        XCTAssertEqual(resets["expiresAt"] as? [String], ["2026-12-25T07:59:00.000Z"])
        XCTAssertEqual(resets["items"] as? [[String: String]], [
            ["id": "g#1", "expiresAt": "2026-12-25T07:59:00.000Z", "type": "weekly"]
        ])
    }

    // MARK: - /v1/history

    func testHistoryReturnsRecordsAndLinesByCard() throws {
        let root = try json(get("/v1/history/claude"))
        XCTAssertEqual(root["schema"] as? String, "openusage.history.v1")
        XCTAssertEqual(root["generatedAt"] as? String, "2026-12-24T04:00:00.000Z")
        let cards = try XCTUnwrap(root["cards"] as? [String: [String: Any]])
        XCTAssertEqual(Set(cards.keys), ["claude", "claude@ab12cd34"])

        let claude = try XCTUnwrap(cards["claude"])
        XCTAssertEqual(claude["since"] as? String, "2026-12-15T04:00:00.000Z")
        let records = try XCTUnwrap(claude["records"] as? [[String: Any]])
        XCTAssertEqual(records.map { $0["at"] as? String }, ["2026-12-16T04:00:00.000Z", "2026-12-23T04:00:00.000Z"])
        XCTAssertEqual(records.first?["kind"] as? String, "point")

        let lines = try XCTUnwrap(claude["lines"] as? [String: [[String: Any]]])
        XCTAssertEqual(Set(lines.keys), ["weekly"])
        XCTAssertEqual(lines["weekly"]?.map { $0["at"] as? String }, [
            "2026-12-22T04:00:00.000Z", "2026-12-25T07:29:00.000Z", "2026-12-25T07:29:00.000Z",
            "2026-12-29T04:00:00.000Z", "2026-12-29T04:00:00.000Z", "2027-01-05T04:00:00.000Z"
        ])
        XCTAssertEqual(lines["weekly"]?.map { $0["value"] as? Double }, [0, 100, 0, 100, 0, 100])
    }

    func testHistorySinceIsReadFromTheQueryAndClampedToMemory() throws {
        XCTAssertEqual(try recordDays("?since=2026-12-20T00:00:00Z"), ["2026-12-23"])
        XCTAssertEqual(try recordDays("?x=1&since=2026-12-20T00%3A00%3A00Z"), ["2026-12-23"])
        XCTAssertEqual(try recordDays("?since=2026-12-23T05:00:00%2B01:00"), ["2026-12-23"])
        XCTAssertEqual(try recordDays("?since=2020-01-01T00:00:00Z"), ["2026-12-01", "2026-12-16", "2026-12-23"])
        let cards = try json(get("/v1/history/claude?since=2020-01-01T00:00:00Z"))["cards"] as? [String: [String: Any]]
        XCTAssertEqual(cards?["claude"]?["since"] as? String, "2026-11-19T04:00:00.000Z")
    }

    func testHistoryErrors() throws {
        XCTAssertEqual(get("/v1/history/nope").status, 404)
        XCTAssertEqual(get("/v1/history").status, 404)
        XCTAssertEqual(LocalUsageAPI.respond(method: "POST", path: "/v1/history/claude", state: state()).status, 405)
        for query in ["since=yesterday", "since", "since=", "since=%FF", "since=%zz", "x=1&since"] {
            let invalid = get("/v1/history/claude?\(query)")
            XCTAssertEqual(invalid.status, 400, query)
            XCTAssertEqual(try json(invalid)["error"] as? String, "invalid_since", query)
        }
        XCTAssertEqual(try (json(get("/v1/history/codex"))["cards"] as? [String: Any])?.count, 0)
    }

    func testAnUnusedCodexWindowHasNoLine() throws {
        var state = state()
        state.snapshots["codex"] = ResetCardFixture.snapshot(
            card: "codex", weekly: 0, resetsAt: now.addingTimeInterval(7 * 86_400), refreshedAt: now
        )
        state.generatedAt = now.addingTimeInterval(240)
        let response = LocalUsageAPI.respond(method: "GET", path: "/v1/history/codex", state: state)
        let cards = try XCTUnwrap(try json(response)["cards"] as? [String: [String: Any]])

        XCTAssertEqual((cards["codex"]?["lines"] as? [String: Any])?.count, 0)
    }

    func testAPathWithOnlyAQueryIsNotFound() {
        XCTAssertEqual(get("?").status, 404)
        XCTAssertEqual(get("?since=2026-12-20T00:00:00Z").status, 404)
        XCTAssertEqual(get("/v1/limits?x=1").status, 200)
    }

    // MARK: - Helpers

    private func state() -> LocalUsageAPI.State {
        var input = Fixture.claudeInput(now: Fixture.windowStart, resets: [Fixture.weekly("2026-12-25T07:59:00Z", id: "g#1")])
        input.limits[.fable] = nil
        return LocalUsageAPI.State(
            enabledOrderedIDs: ["claude"],
            knownIDs: ["claude", "claude@ab12cd34", "codex"],
            snapshots: ["claude": ResetCardFixture.snapshot(weekly: 30, resets: [reset], refreshedAt: now)],
            limitDescriptors: ["claude": ResetCardFixture.descriptors, "codex": ResetCardFixture.descriptors],
            generatedAt: now,
            paceInputs: ["claude": input],
            history: ["2026-12-01", "2026-12-16", "2026-12-23"].map { point("claude", day: $0) }
                + [point("claude@ab12cd34", day: "2026-12-23")]
        )
    }

    private func point(_ card: String, day: String) -> UsageHistoryRecord {
        .point(.init(
            at: utc("\(day)T04:00:00Z"), cardID: card, resource: "weekly", used: 10, limit: 100,
            resetsAt: utc("2026-12-29T04:00:00Z"), windowSeconds: 604_800, pace: 5, plain: 5
        ))
    }

    private func get(_ path: String) -> LocalUsageAPI.Response {
        LocalUsageAPI.respond(method: "GET", path: path, state: state())
    }

    private func json(_ response: LocalUsageAPI.Response) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(response.body)) as? [String: Any])
    }

    private func resource(_ key: String, in state: LocalUsageAPI.State) throws -> [String: Any] {
        let root = try json(LocalUsageAPI.respond(method: "GET", path: "/v1/limits/claude", state: state))
        let card = try XCTUnwrap((root["providers"] as? [String: Any])?["claude"] as? [String: Any])
        return try XCTUnwrap((card["resources"] as? [String: Any])?[key] as? [String: Any])
    }

    private func recordDays(_ query: String) throws -> [String] {
        let cards = try json(get("/v1/history/claude\(query)"))["cards"] as? [String: [String: Any]]
        let records = try XCTUnwrap(cards?["claude"]?["records"] as? [[String: Any]])
        return records.compactMap { ($0["at"] as? String).map { String($0.prefix(10)) } }
    }
}
