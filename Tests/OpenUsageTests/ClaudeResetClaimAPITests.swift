import XCTest
@testable import OpenUsage

/// The Claude reset claim API: request shape, outcome decoding and status parse. The real endpoint is
/// never touched (see the env-gated dry run below).
@MainActor
final class ClaudeResetClaimAPITests: XCTestCase {
    private nonisolated static let config = ClaudeOAuthConfig(
        usageURL: URL(string: "https://api.anthropic.com/api/oauth/usage")!,
        refreshURL: URL(string: "https://platform.claude.com/v1/oauth/token")!,
        clientID: "client"
    )

    // MARK: - Request shape

    func testClaimRequestMatchesClaudeCode() async throws {
        let http = FakeHTTPClient(response: HTTPResponse(statusCode: 200, headers: [:], body: Data("{}".utf8)))
        _ = try await ClaudeUsageClient(httpClient: http).claimResetGrant(
            accessToken: "token-a", organizationUUID: ClaudeResetClaimTests.orgUUID,
            grantID: "opus55-launch-promax-20260921", requestID: ClaudeResetClaimTests.requestID, config: Self.config
        )

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://api.anthropic.com/api/organizations/\(ClaudeResetClaimTests.orgUUID)/reset_rate_limits")
        XCTAssertEqual(request.timeout, 25)
        XCTAssertEqual(request.headers["Authorization"], "Bearer token-a")
        XCTAssertEqual(request.headers["anthropic-beta"], "oauth-2025-04-20")
        XCTAssertEqual(request.headers["Content-Type"], "application/json")
        XCTAssertEqual(request.headers["User-Agent"], "claude-cli/2.1.294 (external, cli)")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: String])
        XCTAssertEqual(payload, [
            "program": "cedar_ember", "grant_id": "opus55-launch-promax-20260921", "request_id": ClaudeResetClaimTests.requestID
        ])
    }

    // MARK: - Outcome decoding

    func testOutcomeTable() {
        func outcome(_ json: String, status: Int = 200) -> ResetClaimOutcome {
            ClaudeProvider.resetClaimOutcome(from: HTTPResponse(statusCode: status, headers: [:], body: Data(json.utf8)))
        }
        let cooldown = OpenUsageISO8601.date(from: "2026-10-18T13:00:00Z")!
        XCTAssertEqual(outcome(#"{"result":"reset","resets_left":0,"cleared":["five_hour","seven_day"]}"#), .success)
        XCTAssertEqual(outcome(#"{"result":"already_used"}"#), .success)
        XCTAssertEqual(outcome(#"{"result":"not_limited"}"#), .nothingToReset)
        XCTAssertEqual(outcome(#"{"result":"ineligible","reason":"tier"}"#), .noCredit)
        for reason in ["no_grant", "unknown_grant"] {
            XCTAssertEqual(outcome(#"{"result":"unavailable","reason":"\#(reason)"}"#), .noCredit, reason)
        }
        for result in ["ineligible", "unavailable"] {
            XCTAssertEqual(outcome(#"{"result":"\#(result)","reason":"not_next_grant"}"#), .notNext, result)
        }
        XCTAssertEqual(outcome(#"{"result":"reset_unconfirmed"}"#), .unconfirmed)
        XCTAssertEqual(outcome(#"{"result":"unavailable","reason":"stamp_indeterminate"}"#), .unconfirmed)
        XCTAssertEqual(outcome(#"{"result":"cooldown","cooldown_until":"2026-10-18T13:00:00Z"}"#), .unavailableNow(until: cooldown))
        XCTAssertEqual(outcome(#"{"result":"unavailable","reason":"paused"}"#), .unavailableNow(until: nil))
        XCTAssertEqual(outcome(#"{"result":"unavailable","reason":"low_priority_active"}"#), .unavailableNow(until: nil))
        XCTAssertEqual(outcome(#"{"result":"unavailable","reason":"not_authorized"}"#), .failed)
        XCTAssertEqual(outcome(#"{"result":"something_new"}"#), .failed)
        XCTAssertEqual(outcome("not json"), .failed)
        XCTAssertEqual(outcome(#"{"result":"reset"}"#, status: 429), .failed)
        XCTAssertEqual(outcome(#"{"result":"reset"}"#, status: 500), .failed)
    }

    // MARK: - Status parse

    func testStatusParseRejectsBlockWithMalformedGrant() {
        XCTAssertNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["resets_left": 1]]]))
        XCTAssertNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["id": "g"]]]))
        XCTAssertNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": ["g"]]))
        XCTAssertNotNil(ClaudeResetGrantStatus.parse(["eligible": true, "grants": [["id": "g", "resets_left": 1]]]))
    }

    func testClaimableGrantAndConfirmCopy() throws {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ClaudeResetClaimTests.grantsBlock.utf8)) as? [String: Any])
        let status = try XCTUnwrap(ClaudeResetGrantStatus.parse(body))
        XCTAssertEqual(status.claimableGrantID, "opus55-launch-promax-20260921")
        XCTAssertEqual(status.confirmDetail, "Refills your session and weekly limits now. This can't be undone.")

        var threeLimits = status
        threeLimits.grants[0].clears = ["five_hour", "seven_day", "seven_day_overage_included"]
        XCTAssertEqual(threeLimits.confirmDetail, "Refills your session, weekly, and Fable limits now. This can't be undone.")
        var fable = status
        fable.grants[0].clears = ["seven_day_overage_included"]
        XCTAssertEqual(fable.confirmDetail, "Refills your Fable limit now. This can't be undone.")

        var ineligible = status
        ineligible.eligible = false
        XCTAssertNil(ineligible.claimableGrantID)
        var noNext = status
        noNext.nextGrantID = nil
        XCTAssertNil(noNext.claimableGrantID)
    }

    // MARK: - Live dry run (never runs by default)

    /// Sends our real claim request with a grant id that matches no grant, so nothing can be spent. The
    /// expected answer is HTTP 200 `unavailable`/`unknown_grant`. Opt in with
    /// OPENUSAGE_LIVE_CLAUDE_CLAIM_DRYRUN=1.
    func testLiveDryRunWithUnknownGrant() async throws {
        guard ProcessInfo.processInfo.environment["OPENUSAGE_LIVE_CLAUDE_CLAIM_DRYRUN"] == "1" else {
            throw XCTSkip("live dry run is opt-in (OPENUSAGE_LIVE_CLAUDE_CLAIM_DRYRUN=1)")
        }
        let authStore = ClaudeAuthStore()
        let client = ClaudeUsageClient()
        let state = try XCTUnwrap(authStore.loadCredentialSet().candidates.first {
            $0.hasUsableAccessToken && authStore.liveUsageAvailability($0) == .available
        }, "no usable Claude login")
        if authStore.needsRefresh(state.oauth) { throw XCTSkip("token needs a refresh; open Claude Code first") }
        let token = try XCTUnwrap(state.oauth.accessToken)
        let config = try authStore.oauthConfig()
        let profile = try ClaudeUsageClient.decodeProfile(try await client.fetchProfile(accessToken: token, config: config))
        let org = try XCTUnwrap(profile.organization?.uuid)

        let response = try await client.claimResetGrant(
            accessToken: token, organizationUUID: org, grantID: "openusage-dryrun-probe",
            requestID: UUID().uuidString, config: config
        )
        print("dry-run claim response (\(response.statusCode)): \(String(decoding: response.body, as: UTF8.self))")
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(ClaudeProvider.resetClaimOutcome(from: response), .noCredit)
    }
}
