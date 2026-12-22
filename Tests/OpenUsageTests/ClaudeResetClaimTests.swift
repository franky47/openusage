import XCTest
@testable import OpenUsage

/// Claiming a Claude reset grant: the provider's full flow, through a stub HTTP client.
@MainActor
final class ClaudeResetClaimTests: XCTestCase {
    private nonisolated static let start = OpenUsageISO8601.date(from: "2026-10-18T12:00:00.000Z")!
    nonisolated static let orgUUID = "6a9f1c2e-1b4d-4c3a-9e8f-0123456789ab"
    nonisolated static let requestID = "11111111-2222-3333-4444-555555555555"
    private nonisolated static let fileCredentials =
        #"{"claudeAiOauth":{"accessToken":"token-a","refreshToken":"refresh-a","expiresAt":4102444800000,"subscriptionType":"max","scopes":["user:profile"]}}"#
    nonisolated static let grantsBlock = """
        {"eligible":true,"at_limit":false,"grants":[{"id":"opus55-launch-promax-20260921","resets_left":1,
        "ends_at":"2026-10-22T16:00:00+00:00","clears":["five_hour","seven_day"],"paused":false,"usable_now":true,
        "use_requires_limit":false}],"next_grant_id":"opus55-launch-promax-20260921"}
        """

    private nonisolated static let nextReset = RateLimitReset(
        id: "opus55-launch-promax-20260921#1",
        expiresAt: OpenUsageISO8601.date(from: "2026-10-22T16:00:00Z")!, type: .weekly
    )

    func testClaimSpendsNextGrantThenRereadsGrants() async throws {
        let http = makeHTTP(claim: { _ in Self.json(#"{"result":"reset","resets_left":0}"#) })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()
        let service = ClaudeResetClaimService(provider: provider)
        XCTAssertTrue(service.canClaim(Self.nextReset))

        let outcome = await service.claim(Self.nextReset, redeemRequestID: Self.requestID)

        XCTAssertEqual(outcome, .success)
        let claims = http.requests.filter { $0.method == "POST" && $0.url.path.hasSuffix("/reset_rate_limits") }
        XCTAssertEqual(claims.map(\.url.path), ["/api/organizations/\(Self.orgUUID)/reset_rate_limits"])
        XCTAssertEqual(try requestID(claims[0]), Self.requestID)
        XCTAssertNil(provider.resetGrantsCheck)
        XCTAssertFalse(service.canClaim(Self.nextReset))
    }

    /// Regression: every node offered Use, but a claim always spends Anthropic's next grant.
    func testUseIsOfferedOnlyOnTheFirstResetOfTheNextGrant() async throws {
        let grants = """
            {"eligible":true,"grants":[
              {"id":"other","resets_total":1,"resets_left":1,"ends_at":"2026-10-20T00:00:00Z","clears":["seven_day"]},
              {"id":"next","resets_total":2,"resets_left":2,"ends_at":"2026-10-22T00:00:00Z","clears":["seven_day"]}
            ],"next_grant_id":"next"}
            """
        let http = makeHTTP(grants: grants, claim: { _ in Self.json(#"{"result":"reset","resets_left":1}"#) })
        let provider = makeProvider(http: http)
        let snapshot = await provider.refresh()
        XCTAssertFalse(snapshot.limitsAreHeld)
        guard case .values(_, _, _, let resets, _, _) = snapshot.line(label: "Rate Limit Resets") else {
            return XCTFail("expected a resets row")
        }
        let service = ClaudeResetClaimService(provider: provider)

        XCTAssertEqual(resets.map(\.id), ["other#1", "next#1", "next#2"])
        XCTAssertEqual(resets.filter(service.canClaim).map(\.id), ["next#1"])

        let refused = await service.claim(resets[0], redeemRequestID: Self.requestID)
        XCTAssertEqual(refused, .notNext, "the reset is still held, so the popover must keep it")
        XCTAssertFalse(http.requests.contains { $0.url.path.hasSuffix("/reset_rate_limits") })
    }

    func testOnlyASuccessfulClaimIsReportedAsUsedAndBeforeTheRefresh() async {
        for (answer, expected) in [
            (#"{"result":"reset"}"#, ["used \(Self.nextReset.id)", "refresh"]),
            (#"{"result":"not_limited"}"#, ["refresh"])
        ] {
            let provider = makeProvider(http: makeHTTP(claim: { _ in Self.json(answer) }))
            _ = await provider.refresh()
            var events: [String] = []
            let service = ClaudeResetClaimService(
                provider: provider,
                onResetUsed: { events.append("used \($0.itemID)") },
                refreshAfterClaim: { events.append("refresh") }
            )
            _ = await service.claim(Self.nextReset, redeemRequestID: Self.requestID)
            XCTAssertEqual(events, expected)
        }
    }

    func testAClaimReportsTheUseThatLandedAndTheLimitsItCleared() async {
        let grants = """
            {"eligible":true,"grants":[
              {"id":"next","resets_total":2,"resets_left":2,"ends_at":"2026-10-22T00:00:00Z","clears":["seven_day"]}
            ],"next_grant_id":"next"}
            """
        let cases: [(answer: String, itemID: String, resources: [String])] = [
            (#"{"result":"reset","resets_left":1,"cleared":["five_hour","seven_day","seven_day_overage_included"]}"#,
             "next#1", ["weekly", "fable"]),
            (#"{"result":"reset","resets_left":1,"cleared":["seven_day"]}"#, "next#1", ["weekly", "fable"]),
            (#"{"result":"reset","resets_left":0,"cleared":["seven_day_overage_included"]}"#, "next#2", ["weekly", "fable"]),
            (#"{"result":"reset","resets_left":null,"cleared":["five_hour","new_name"]}"#, "next#1", []),
            (#"{"result":"reset","resets_left":7}"#, "next#1", [])
        ]
        for (answer, itemID, resources) in cases {
            let provider = makeProvider(http: makeHTTP(grants: grants, claim: { _ in Self.json(answer) }))
            _ = await provider.refresh()
            var used: [SpentReset] = []
            let service = ClaudeResetClaimService(provider: provider, onResetUsed: { used.append($0) })
            let picked = RateLimitReset(id: "next#1", expiresAt: Self.nextReset.expiresAt, type: .weekly)
            _ = await service.claim(picked, redeemRequestID: Self.requestID)
            XCTAssertEqual(used, [SpentReset(itemID: itemID, resources: resources, sentAt: Self.start)], answer)
        }
    }

    func testALostClaimIsReportedWithItsFirstSendTimeOnlyWhenItHadLanded() async {
        for (answer, expected) in [("already_used", Self.start), ("reset", Self.start.addingTimeInterval(600))] {
            let serverDown = RateLimitSwitch()
            serverDown.on = true
            let clock = TestClock(Self.start)
            let provider = makeProvider(http: makeHTTP(claim: { _ in
                serverDown.on
                    ? HTTPResponse(statusCode: 502, headers: [:], body: Data())
                    : Self.json(#"{"result":"\#(answer)"}"#)
            }), clock: clock)
            _ = await provider.refresh()
            var used: [SpentReset] = []
            let service = ClaudeResetClaimService(provider: provider, onResetUsed: { used.append($0) })

            _ = await service.claim(Self.nextReset, redeemRequestID: Self.requestID)
            XCTAssertEqual(used, [])
            clock.set(Self.start.addingTimeInterval(600))
            serverDown.on = false
            _ = await service.claim(Self.nextReset, redeemRequestID: Self.requestID)
            XCTAssertEqual(used.map(\.sentAt), [expected], answer)
        }
    }

    func testAnUnsettledClaimKeepsItsFirstSendTimeUntilItIsAnswered() async throws {
        for unsettledAnswers in [
            [#"{"result":"reset_unconfirmed"}"#],
            [#"{"result":"unavailable","reason":"stamp_indeterminate"}"#],
            [#"{"result":"reset_unconfirmed"}"#, #"{"result":"cooldown"}"#]
        ] {
            let answers = AnswerQueue(unsettledAnswers + [#"{"result":"already_used"}"#])
            let clock = TestClock(Self.start)
            let http = makeHTTP(claim: { _ in Self.json(answers.next()) })
            let provider = makeProvider(http: http, clock: clock)
            _ = await provider.refresh()
            var used: [SpentReset] = []
            let service = ClaudeResetClaimService(
                provider: provider, onResetUsed: { used.append($0) },
                refreshAfterClaim: { _ = await provider.refresh() }
            )

            for index in unsettledAnswers.indices {
                _ = await service.claim(Self.nextReset, redeemRequestID: "confirm-\(index)")
                clock.set(clock.now.addingTimeInterval(600))
            }
            XCTAssertEqual(used, [])
            let outcome = await service.claim(Self.nextReset, redeemRequestID: "last-confirm")

            XCTAssertEqual(outcome, .success)
            XCTAssertEqual(used.map(\.sentAt), [Self.start], "\(unsettledAnswers)")
            XCTAssertEqual(Set(try claims(http).map(requestID)), ["confirm-0"])
        }
    }

    func testTheNextResetOfAGrantDoesNotReuseALostClaimsRequestID() async throws {
        let landed = RateLimitSwitch()
        let http = makeHTTP(grants: Self.twoUseGrant(left: landed.on ? 1 : 2), claim: { _ in
            if landed.on { return Self.json(#"{"result":"reset","resets_left":0}"#) }
            landed.on = true
            return HTTPResponse(statusCode: 502, headers: [:], body: Data())
        })
        let clock = TestClock(Self.start)
        let provider = makeProvider(http: http, clock: clock)
        _ = await provider.refresh()
        var used: [SpentReset] = []
        let service = ClaudeResetClaimService(provider: provider, onResetUsed: { used.append($0) })
        func reset(_ id: String) -> RateLimitReset {
            RateLimitReset(id: id, expiresAt: Self.nextReset.expiresAt, type: .weekly)
        }

        let lost = await service.claim(reset("next#1"), redeemRequestID: "first-reset")
        clock.set(Self.start.addingTimeInterval(ClaudeProvider.resetGrantsCheckInterval))
        _ = await provider.refresh()
        let next = await service.claim(reset("next#2"), redeemRequestID: "second-reset")

        XCTAssertEqual(lost, .failed)
        XCTAssertEqual(next, .success)
        XCTAssertEqual(try claims(http).map(requestID), ["first-reset", "second-reset"])
        XCTAssertEqual(used.map(\.itemID), ["next#2"])
    }

    func testAClaimAnthropicRefusesAsNotNextRereadsTheNextGrant() async {
        let refused = RateLimitSwitch()
        let http = makeHTTP(grants: refused.on ? Self.twoUseGrant(left: 2) : Self.grantsBlock, claim: { _ in
            refused.on = true
            return Self.json(#"{"result":"unavailable","reason":"not_next_grant"}"#)
        })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()
        let service = ClaudeResetClaimService(
            provider: provider, refreshAfterClaim: { _ = await provider.refresh() }
        )

        let outcome = await service.claim(Self.nextReset, redeemRequestID: Self.requestID)

        XCTAssertEqual(outcome, .notNext, "the reset is still held, so the popover must keep it")
        XCTAssertEqual(provider.resetGrantsCheck?.status?.claimableResetID, "next#1")
    }

    func testAuthRejectionNeverFallsBackToAnotherLogin() async throws {
        let keychainCredentials = Self.fileCredentials.replacingOccurrences(of: "token-a", with: "token-k")
        let http = makeHTTP(claim: { _ in HTTPResponse(statusCode: 401, headers: [:], body: Data()) })
        let provider = makeProvider(http: http, keychain: FakeKeychain(keychainCredentials))
        _ = await provider.refresh()
        let grantsLogin = try XCTUnwrap(http.requests.last { $0.isClaudeResetGrantsCheck }?.headers["Authorization"])

        let outcome = await provider.claimResetGrant(redeemRequestID: Self.requestID)

        XCTAssertEqual(outcome, .failed)
        let claims = http.requests.filter { $0.url.path.hasSuffix("/reset_rate_limits") }
        XCTAssertEqual(claims.map { $0.headers["Authorization"] }, [grantsLogin])
    }

    func testRetryAfterAnUnsettledClaimReusesItsRequestID() async throws {
        let serverDown = RateLimitSwitch()
        let throttled = RateLimitSwitch()
        serverDown.on = true
        let http = makeHTTP(claim: { _ in
            if serverDown.on { return HTTPResponse(statusCode: 502, headers: [:], body: Data()) }
            if throttled.on { return HTTPResponse(statusCode: 429, headers: [:], body: Data()) }
            return Self.json(#"{"result":"already_used"}"#)
        })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()

        let first = await provider.claimResetGrant(redeemRequestID: "first-confirm")
        serverDown.on = false
        throttled.on = true
        let refused = await provider.claimResetGrant(redeemRequestID: "second-confirm")
        throttled.on = false
        let retry = await provider.claimResetGrant(redeemRequestID: "reopened-popover")

        XCTAssertEqual(first, .failed)
        XCTAssertEqual(refused, .failed)
        XCTAssertEqual(retry, .success)
        let claims = http.requests.filter { $0.url.path.hasSuffix("/reset_rate_limits") }
        XCTAssertEqual(try claims.map(requestID), ["first-confirm", "first-confirm", "first-confirm"])
        XCTAssertTrue(provider.unsettledResetClaims.isEmpty)
    }

    func testClaimLiftsTheRateLimitCooldown() async {
        let usage = RateLimitSwitch()
        let http = makeHTTP(rateLimited: usage, claim: { _ in Self.json(#"{"result":"reset"}"#) })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()
        usage.on = true
        _ = await provider.refresh()
        let beforeClaim = http.requests.count

        let outcome = await provider.claimResetGrant(redeemRequestID: Self.requestID)
        usage.on = false
        _ = await provider.refresh()

        XCTAssertEqual(outcome, .success)
        let afterClaim = http.requests.dropFirst(beforeClaim)
        XCTAssertTrue(
            afterClaim.contains { $0.url.path == "/api/oauth/usage" && !$0.isClaudeResetGrantsCheck },
            "the post-claim refresh must fetch live usage instead of serving the pre-claim cache"
        )
    }

    func testNoClaimWithoutAClaimableGrant() async {
        let http = makeHTTP(grants: #"{"eligible":false,"ineligible_reason":"tier","grants":[]}"#, claim: { _ in
            XCTFail("must not claim")
            return HTTPResponse(statusCode: 500, headers: [:], body: Data())
        })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()

        XCTAssertFalse(ClaudeResetClaimService(provider: provider).canClaim(Self.nextReset))
        let outcome = await provider.claimResetGrant(redeemRequestID: Self.requestID)
        XCTAssertEqual(outcome, .noCredit)
    }

    func testMalformedRequestIDIsRefusedBeforeSending() async {
        let http = makeHTTP(claim: { _ in
            XCTFail("must not claim")
            return HTTPResponse(statusCode: 500, headers: [:], body: Data())
        })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()

        let outcome = await provider.claimResetGrant(redeemRequestID: "not a valid id!")
        XCTAssertEqual(outcome, .failed)
        XCTAssertNotNil(provider.resetGrantsCheck)
    }

    func testRefusedClaimKeepsTheCache() async {
        let http = makeHTTP(claim: { _ in Self.json(#"{"result":"not_limited","reason":null}"#) })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()

        let outcome = await provider.claimResetGrant(redeemRequestID: Self.requestID)

        XCTAssertEqual(outcome, .nothingToReset)
        XCTAssertNotNil(provider.resetGrantsCheck?.status, "a refused claim changed nothing, so the hourly check stands")
    }

    func testFailedClaimKeepsTheGrantsCheck() async {
        let http = makeHTTP(claim: { _ in HTTPResponse(statusCode: 500, headers: [:], body: Data("oops".utf8)) })
        let provider = makeProvider(http: http)
        _ = await provider.refresh()

        let outcome = await provider.claimResetGrant(redeemRequestID: Self.requestID)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNotNil(provider.resetGrantsCheck?.status)
    }

    // MARK: - Helpers

    private nonisolated static func twoUseGrant(left: Int) -> String {
        """
        {"eligible":true,"grants":[
          {"id":"next","resets_total":2,"resets_left":\(left),"ends_at":"2026-10-22T00:00:00Z","clears":["seven_day"]}
        ],"next_grant_id":"next"}
        """
    }

    private func claims(_ http: RoutingHTTPClient) -> [HTTPRequest] {
        http.requests.filter { $0.url.path.hasSuffix("/reset_rate_limits") }
    }

    private func makeHTTP(
        grants: @autoclosure @escaping @Sendable () -> String = grantsBlock,
        rateLimited: RateLimitSwitch = RateLimitSwitch(),
        claim: @escaping @Sendable (HTTPRequest) -> HTTPResponse
    ) -> RoutingHTTPClient {
        RoutingHTTPClient { request in
            switch request.url.path {
            case "/api/oauth/usage" where rateLimited.on:
                return HTTPResponse(statusCode: 429, headers: ["Retry-After": "3600"], body: Data())
            case "/api/oauth/usage":
                return request.isClaudeResetGrantsCheck
                    ? Self.json(#"{"cedar_ember":\#(grants())}"#)
                    : Self.json(#"{"five_hour":{"utilization":100,"resets_at":"2099-01-01T00:00:00.000Z"}}"#)
            case "/api/oauth/profile":
                return Self.json(#"{"account":{"uuid":"acct"},"organization":{"uuid":"\#(Self.orgUUID)","organization_type":"claude_max"}}"#)
            case "/api/organizations/\(Self.orgUUID)/reset_rate_limits":
                return claim(request)
            default:
                return HTTPResponse(statusCode: 404, headers: [:], body: Data())
            }
        }
    }

    private func makeProvider(
        http: RoutingHTTPClient, keychain: FakeKeychain = FakeKeychain(), clock: TestClock = TestClock(start)
    ) -> ClaudeProvider {
        let authStore = ClaudeAuthStore(
            environment: FakeEnvironment(["CLAUDE_CONFIG_DIR": "/tmp/claude"]),
            files: FakeFiles(["/tmp/claude/.credentials.json": Self.fileCredentials]),
            keychain: keychain,
            now: { clock.now }
        )
        return ClaudeProvider(
            authStore: authStore,
            usageClient: ClaudeUsageClient(httpClient: http),
            logUsageScanner: ClaudeLogFixture.scanner(home: nil),
            now: { clock.now },
            pricing: { TestPricing.bundled }
        )
    }

    private func requestID(_ request: HTTPRequest) throws -> String? {
        let body = try XCTUnwrap(request.body)
        return (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["request_id"] as? String
    }

    private nonisolated static func json(_ text: String) -> HTTPResponse {
        HTTPResponse(statusCode: 200, headers: [:], body: Data(text.utf8))
    }
}

private final class AnswerQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String]

    init(_ answers: [String]) { self.answers = answers }

    func next() -> String { lock.withLock { answers.removeFirst() } }
}

/// Makes the mock usage endpoint answer 429 while `on`.
private final class RateLimitSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
