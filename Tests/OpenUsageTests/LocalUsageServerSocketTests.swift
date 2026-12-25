import XCTest
@testable import OpenUsage

/// Real HTTP over a loopback socket, on a port the system picks, so the tests never clash with a
/// running app on 6736. They cover what the pure parser tests can't: header and body reading.
@MainActor
final class LocalUsageServerSocketTests: XCTestCase {
    private var server: LocalUsageServer!
    private var pushed: [LocalLimitsPush.Request] = []
    private let session = URLSession(configuration: .ephemeral)

    private let weekly = #"{"source":"t3code","resources":{"weekly":{"used":85,"limit":100,"resetsAt":"2026-12-29T04:00:00.000Z","observedAt":"2026-12-24T17:41:04.267Z"}}}"#

    override func setUp() async throws {
        let descriptors = ClaudeProvider().widgetDescriptors
        server = LocalUsageServer(
            port: 0,
            state: {
                LocalUsageAPI.State(
                    enabledOrderedIDs: ["claude"],
                    knownIDs: ["claude"],
                    snapshots: [:],
                    limitDescriptors: ["claude": descriptors]
                )
            },
            defaultLogins: { [:] },
            pushLimits: { [weak self] request in
                self?.pushed.append(request)
                return Set(request.limits.keys)
            }
        )
        server.start()
        for _ in 0..<200 where server.boundPort == nil || server.boundPort == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(server.boundPort)
    }

    override func tearDown() async throws {
        server.stop()
    }

    private func send(
        _ method: String, _ path: String, body: Data? = nil, headers: [String: String] = [:]
    ) async throws -> (Int, String) {
        let port = try XCTUnwrap(server.boundPort)
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)")))
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        return (try XCTUnwrap(response as? HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
    }

    func testAPostedReadingReachesTheStoreAndTheReplyNamesIt() async throws {
        let (status, body) = try await send(
            "POST", "/v1/limits/claude", body: Data(weekly.utf8), headers: ["Content-Type": "application/json"]
        )
        XCTAssertEqual(status, 200)
        XCTAssertEqual(body, #"{"applied":["weekly"],"ignored":[]}"#)
        XCTAssertEqual(pushed.map(\.cardID), ["claude"])
        XCTAssertEqual(pushed.first?.limits["weekly"]?.used, 85)
    }

    func testAPostFromAWebPageIsRefused() async throws {
        let (status, _) = try await send(
            "POST", "/v1/limits/claude", body: Data(weekly.utf8),
            headers: ["Content-Type": "application/json", "Origin": "https://example.com"]
        )
        XCTAssertEqual(status, 403)
        XCTAssertTrue(pushed.isEmpty)
    }

    func testABodyOverTheLimitIsRefusedBeforeItIsRead() async throws {
        let (status, _) = try await send(
            "POST", "/v1/limits/claude", body: Data(count: LocalLimitsPush.maxBodyBytes + 1),
            headers: ["Content-Type": "application/json"]
        )
        XCTAssertEqual(status, 413)
        XCTAssertTrue(pushed.isEmpty)
    }

    func testLimitsCanBeRead() async throws {
        let (status, _) = try await send("GET", "/v1/limits")
        XCTAssertEqual(status, 200)
    }
}
