import XCTest
@testable import OpenUsage

/// The Claude "Rate Limit Resets" row, read from the usage body's `cedar_ember` block (Anthropic's one-off
/// usage-limit reset grants). Read-only for now: no claim flow.
final class ClaudeResetGrantsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000) // 2026-09-21

    private func resetsLine(_ json: String) throws -> MetricLine? {
        let response = HTTPResponse(statusCode: 200, headers: [:], body: Data(json.utf8))
        return try ClaudeUsageMapper.mapResetGrantsResponse(response, now: now)
    }

    private func countAndExpiries(_ line: MetricLine?) -> (Double?, [Date])? {
        guard case .values(_, let values, _, let resets, _, _) = line else { return nil }
        return (values.first?.number, resets.map(\.expiresAt))
    }

    private func resets(_ line: MetricLine?) -> [RateLimitReset] {
        guard case .values(_, _, _, let resets, _, _) = line else { return [] }
        return resets
    }

    func testMapsEachRemainingResetWithItsGrantDeadline() throws {
        // Shape from a live Max 20x response (the Opus 5.5 launch grant), plus a second grant with two
        // resets left so both share one deadline.
        let line = try resetsLine("""
        { "cedar_ember": {
            "eligible": true, "at_limit": false, "exhausted": [],
            "grants": [
              { "id": "opus55-launch-promax-20260921", "resets_total": 1, "resets_left": 1,
                "starts_at": "2026-09-22T16:00:00+00:00", "ends_at": "2026-10-22T16:00:00+00:00",
                "clears": ["five_hour", "seven_day"], "paused": false, "usable_now": true },
              { "id": "other", "resets_total": 2, "resets_left": 2, "ends_at": "2026-10-01T00:00:00+00:00" },
              { "id": "spent", "resets_total": 1, "resets_left": 0, "ends_at": "2026-10-05T00:00:00+00:00" },
              { "id": "lapsed", "resets_total": 1, "resets_left": 1, "ends_at": "2026-09-01T00:00:00+00:00" }
            ],
            "next_grant_id": "opus55-launch-promax-20260921" } }
        """)

        let (count, expiries) = try XCTUnwrap(countAndExpiries(line))
        XCTAssertEqual(count, 3)
        XCTAssertEqual(expiries, [
            OpenUsageISO8601.date(from: "2026-10-01T00:00:00+00:00")!,
            OpenUsageISO8601.date(from: "2026-10-01T00:00:00+00:00")!,
            OpenUsageISO8601.date(from: "2026-10-22T16:00:00+00:00")!
        ])
    }

    func testGrantWithoutDeadlineCountsWithNoExpiry() throws {
        let line = try resetsLine(#"{"cedar_ember":{"eligible":true,"grants":[{"id":"g","resets_left":1,"ends_at":null}]}}"#)
        let (count, expiries) = try XCTUnwrap(countAndExpiries(line))
        XCTAssertEqual(count, 1)
        XCTAssertEqual(expiries, [])
    }

    func testIneligibleAccountReadsZeroAvailable() throws {
        let line = try resetsLine(#"{"cedar_ember":{"eligible":false,"ineligible_reason":"tier","grants":[{"id":"g","resets_left":1}]}}"#)
        let (count, expiries) = try XCTUnwrap(countAndExpiries(line))
        XCTAssertEqual(count, 0)
        XCTAssertEqual(expiries, [])
    }

    func testMissingOrNullBlockEmitsNoRow() throws {
        XCTAssertNil(try resetsLine(#"{"cedar_ember":null}"#))
        XCTAssertNil(try resetsLine(#"{"five_hour":{"utilization":3}}"#))
    }

    func testAGrantCountTooLargeForAnIntDropsTheBlock() {
        XCTAssertNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["id": "g", "resets_left": 1e300]]]))
    }

    /// A count that large would build an expiry list too big to allocate, or overflow the total.
    func testAnImplausibleGrantCountDropsTheBlock() {
        let endsAt = "2099-01-01T00:00:00Z"
        XCTAssertNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["id": "g", "resets_left": 2e18, "ends_at": endsAt]]]))
        XCTAssertNotNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["id": "g", "resets_left": 1000, "ends_at": endsAt]]]))
    }

    func testResetGrantsRequestMatchesClaudeCode() {
        let url = ClaudeUsageClient.resetGrantsURL(URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        XCTAssertEqual(url.absoluteString, "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")
    }

    func testResetGrantsRequestIdentifiesAsClaudeCode() async throws {
        // Anthropic gates reset grants by client surface: an unrecognized User-Agent (we used to send
        // `claude-code/2.1.69`) comes back `eligible: false, ineligible_reason: "surface"` with no grants.
        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8)))
        let config = ClaudeOAuthConfig(
            usageURL: URL(string: "https://api.anthropic.com/api/oauth/usage")!,
            refreshURL: URL(string: "https://platform.claude.com/v1/oauth/token")!,
            clientID: "client"
        )
        _ = try await ClaudeUsageClient(httpClient: http).fetchResetGrants(accessToken: "token", config: config)
        let userAgent = try XCTUnwrap(http.requests.first?.headers["User-Agent"])
        XCTAssertTrue(userAgent.hasPrefix("claude-cli/"), userAgent)
        XCTAssertTrue(userAgent.hasSuffix("(external, cli)"), userAgent)
    }

    func testPopoverEntriesStayDistinctWhenResetsShareADeadline() {
        let deadline = now.addingTimeInterval(10 * 86_400)
        let entries = RateLimitResetsDetail.entries(
            from: ["g#1", "g#2"].map { RateLimitReset(id: $0, expiresAt: deadline, type: .weekly) }, now: now
        )
        XCTAssertEqual(entries.map(\.number), [1, 2])
        XCTAssertEqual(entries.map(\.id), ["g#1", "g#2"])
    }

    // MARK: - Reset items

    func testEachUseLeftIsOneItemSortedByDeadline() throws {
        let line = try resetsLine("""
        {"cedar_ember":{"eligible":true,"grants":[
          {"id":"late","resets_total":1,"resets_left":1,"ends_at":"2026-10-22T16:00:00Z","clears":["five_hour","seven_day"]},
          {"id":"soon","resets_total":2,"resets_left":2,"ends_at":"2026-10-01T00:00:00Z","clears":["seven_day_mystery"]}
        ]}}
        """)
        let soon = OpenUsageISO8601.date(from: "2026-10-01T00:00:00Z")!
        let late = OpenUsageISO8601.date(from: "2026-10-22T16:00:00Z")!
        XCTAssertEqual(resets(line), [
            RateLimitReset(id: "soon#1", expiresAt: soon, type: .unknown),
            RateLimitReset(id: "soon#2", expiresAt: soon, type: .unknown),
            RateLimitReset(id: "late#1", expiresAt: late, type: .weekly)
        ])
    }

    /// The reset you spend leaves the list, and the one you still hold keeps its ID.
    func testUsingOneResetOfAGrantKeepsTheIDOfTheOther() throws {
        let line = try resetsLine("""
        {"cedar_ember":{"eligible":true,"grants":[
          {"id":"g","resets_total":2,"resets_left":1,"ends_at":"2026-10-01T00:00:00Z","clears":["seven_day"]}
        ]}}
        """)
        XCTAssertEqual(resets(line).map(\.id), ["g#2"])
    }

    func testOnlyAPlainSevenDayClearIsAWeeklyReset() throws {
        func type(_ clears: String) throws -> RateLimitReset.Kind? {
            resets(try resetsLine("""
            {"cedar_ember":{"eligible":true,"grants":[
              {"id":"g","resets_left":1,"ends_at":"2026-10-01T00:00:00Z","clears":\(clears)}
            ]}}
            """)).first?.type
        }
        XCTAssertEqual(try type(#"["five_hour","seven_day","seven_day_overage_included"]"#), .weekly)
        XCTAssertEqual(try type(#"["seven_day_overage_included"]"#), .fable)
        XCTAssertEqual(try type(#"["five_hour"]"#), .unknown)
        XCTAssertEqual(try type(#"["seven_day_fable"]"#), .unknown)
        XCTAssertEqual(try type(#"[{"model":"fable"}]"#), .unknown)
        XCTAssertEqual(try type("null"), .unknown)
    }
}
