import XCTest
@testable import OpenUsage

@MainActor
final class LocalLimitsPushTests: XCTestCase {
    private let now = OpenUsageISO8601.date(from: "2026-12-24T17:42:00.000Z")!
    private let json = ["content-type": "application/json"]

    private func state(
        knownIDs: Set<String> = ["claude", "codex"], defaultLogins: [String: LocalUsageAPI.DefaultLogin] = [:]
    ) -> LocalUsageAPI.State {
        let descriptors = ClaudeProvider().widgetDescriptors
        return LocalUsageAPI.State(
            enabledOrderedIDs: Array(knownIDs),
            knownIDs: knownIDs,
            snapshots: [:],
            limitDescriptors: Dictionary(uniqueKeysWithValues: knownIDs.map { ($0, descriptors) }),
            defaultLogins: defaultLogins
        )
    }

    private func body(_ resources: String) -> Data {
        Data(#"{"source":"t3code","resources":{\#(resources)}}"#.utf8)
    }

    private let weekly = #""weekly":{"used":85,"limit":100,"resetsAt":"2026-12-29T04:00:00.000Z","observedAt":"2026-12-24T17:41:04.267Z"}"#

    private func parse(
        path: String = "/v1/limits/claude", headers: [String: String]? = nil, body: Data, state: LocalUsageAPI.State? = nil
    ) -> LocalLimitsPush.Parsed {
        LocalLimitsPush.parse(path: path, headers: headers ?? json, body: body, state: state ?? self.state(), now: now)
    }

    private func rejection(_ parsed: LocalLimitsPush.Parsed) -> (Int, String)? {
        guard case .rejected(let response) = parsed, let body = response.body else { return nil }
        return (response.status, String(decoding: body, as: UTF8.self))
    }

    func testValidBodyParses() {
        let parsed = parse(body: body(weekly))

        XCTAssertEqual(parsed, .request(.init(
            cardID: "claude",
            source: "t3code",
            limits: ["weekly": PushedLimit(
                used: 85, limit: 100,
                resetsAt: OpenUsageISO8601.date(from: "2026-12-29T04:00:00.000Z"),
                observedAt: OpenUsageISO8601.date(from: "2026-12-24T17:41:04.267Z")!
            )]
        )))
    }

    func testWindowLengthIsRead() {
        let session = #""session":{"used":5,"limit":100,"windowSeconds":18000,"observedAt":"2026-12-24T17:41:04.267Z"}"#

        guard case .request(let request) = parse(body: body(session)) else { return XCTFail("expected a request") }
        XCTAssertEqual(request.limits["session"]?.windowSeconds, 18_000)
    }

    func testReadingFromALittleAheadCountsAsSeenNow() {
        let ahead = #""weekly":{"used":85,"limit":100,"observedAt":"2026-12-24T17:44:00.000Z"}"#

        guard case .request(let request) = parse(body: body(ahead)) else { return XCTFail("expected a request") }
        XCTAssertEqual(request.limits["weekly"]?.observedAt, now)
    }

    func testCharsetInContentTypeIsFine() {
        let parsed = parse(headers: ["content-type": "application/json; charset=utf-8"], body: body(weekly))

        XCTAssertNil(rejection(parsed))
    }

    func testBrowserRequestIsForbidden() {
        let parsed = parse(headers: ["content-type": "application/json", "origin": "https://example.com"], body: body(weekly))

        XCTAssertEqual(rejection(parsed)?.0, 403)
    }

    func testNonJSONContentTypeIsRefused() {
        let parsed = parse(headers: ["content-type": "text/plain"], body: body(weekly))

        XCTAssertEqual(rejection(parsed)?.0, 415)
    }

    func testUnknownProviderIsNotFound() {
        let parsed = parse(path: "/v1/limits/nope", body: body(weekly))

        XCTAssertEqual(rejection(parsed)?.0, 404)
    }

    /// After a swap, the bare `claude` card keeps the earlier login; Claude Code's numbers belong to the new one.
    func testFamilyGoesToTheCardOfTheCurrentLogin() {
        let cards = state(knownIDs: ["claude", "claude@ab12cd34"], defaultLogins: ["claude": .card("claude@ab12cd34")])

        guard case .request(let request) = parse(body: body(weekly), state: cards) else {
            return XCTFail("expected a request")
        }
        XCTAssertEqual(request.cardID, "claude@ab12cd34")
    }

    func testCardIDNamesThatCard() {
        let cards = state(knownIDs: ["claude", "claude@ab12cd34"], defaultLogins: ["claude": .card("claude")])

        guard case .request(let request) = parse(path: "/v1/limits/claude@ab12cd34", body: body(weekly), state: cards) else {
            return XCTFail("expected a request")
        }
        XCTAssertEqual(request.cardID, "claude@ab12cd34")
    }

    func testALoginWithoutACardIsRefused() {
        let parsed = parse(body: body(weekly), state: state(defaultLogins: ["claude": .noCard]))

        XCTAssertEqual(rejection(parsed)?.1, #"{"error":"unknown_login"}"#)
    }

    func testFamilyWithSeveralCardsIsAmbiguous() {
        let parsed = parse(body: body(weekly), state: state(knownIDs: ["claude", "claude@ab12cd34"]))

        XCTAssertEqual(rejection(parsed)?.0, 409)
        XCTAssertEqual(rejection(parsed)?.1, #"{"error":"ambiguous_provider"}"#)
    }

    func testResourceThatCannotBePushedIsRefused() {
        let extra = #""extraUsage":{"used":5,"limit":100,"observedAt":"2026-12-24T17:41:04.267Z"}"#

        XCTAssertEqual(rejection(parse(body: body(extra)))?.1, #"{"error":"unknown_resource"}"#)
    }

    func testInvalidBodiesAreRefused() {
        let bodies = [
            Data("not json".utf8),
            body(""),
            body(#""weekly":{"used":85,"limit":100}"#),
            body(#""weekly":{"used":-1,"limit":100,"observedAt":"2026-12-24T17:41:04.267Z"}"#),
            body(#""weekly":{"used":85,"limit":0,"observedAt":"2026-12-24T17:41:04.267Z"}"#),
            body(#""weekly":{"used":85,"limit":100,"observedAt":"yesterday"}"#),
            body(#""weekly":{"used":85,"limit":100,"resetsAt":"soon","observedAt":"2026-12-24T17:41:04.267Z"}"#),
            body(#""weekly":{"used":85,"limit":100,"observedAt":"2026-12-24T17:48:00.000Z"}"#),
            body(#""weekly":{"used":85,"limit":100,"windowSeconds":0,"observedAt":"2026-12-24T17:41:04.267Z"}"#)
        ]

        for body in bodies {
            XCTAssertEqual(rejection(parse(body: body))?.1, #"{"error":"invalid_body"}"#, String(decoding: body, as: UTF8.self))
        }
    }

    func testResponseListsAppliedAndIgnoredKeys() {
        let response = LocalLimitsPush.response(requested: ["weekly", "fable", "session"], applied: ["weekly"])

        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(
            String(decoding: response.body ?? Data(), as: UTF8.self),
            #"{"applied":["weekly"],"ignored":["fable","session"]}"#
        )
    }
}
