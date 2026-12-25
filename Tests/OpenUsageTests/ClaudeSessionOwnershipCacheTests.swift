import Foundation
import Synchronization
import XCTest
@testable import OpenUsage

/// Finding a session's owner means searching its whole log, and a month of logs can run to many
/// gigabytes. A growing log is searched only past the part already searched, and the results outlive
/// the app, so neither a refresh nor a launch reads every log again.
final class ClaudeSessionOwnershipCacheTests: XCTestCase {
    private let orgA = #"{"ownerOrganizationUuid":"org-a","ownerAccountUuid":"user-a"}"#
    private let orgB = #"{"ownerOrganizationUuid":"org-b"}"#
    private var home: URL!
    private var cacheDirectory: URL!

    private var pricing: ModelPricing {
        ModelPricing(supplement: PricingSupplement(),
                     primary: PricingCatalog(entries: [:]), secondary: PricingCatalog(entries: [:]))
    }

    private var sessionURL: URL { home.appendingPathComponent(".claude/projects/workspace/session.jsonl") }

    override func setUpWithError() throws {
        let usage = ClaudeLogFixture.usageLine(
            timestamp: OpenUsageISO8601.string(from: Date()), input: 10, output: 5, costUSD: 0.25
        )
        home = try ClaudeLogFixture.makeUserHome(claudeFiles: ["workspace/session.jsonl": orgA + "\n" + usage + "\n"])
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenUsageTests.ClaudeOwnership.\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    private final class Reads: Sendable {
        let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
    }

    private func scanner(reads: Reads) -> ClaudeLogUsageScanner {
        let home: URL = home
        return ClaudeLogUsageScanner(
            environment: FakeEnvironment([:]), homeDirectory: { home },
            incrementalScanner: IncrementalJSONLScanner<ClaudeLogUsageScanner.Entry>(),
            organizationUUID: "org-a",
            readOwnershipData: { url in
                reads.count.withLock { $0 += 1 }
                return try Data(contentsOf: url)
            },
            ownershipCache: ClaudeSessionOwnershipCache(
                fileURL: cacheDirectory.appendingPathComponent("claude-session-ownership.json")
            )
        )
    }

    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: sessionURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    func testIdentitiesCombineLikeOneSearch() {
        let a = ClaudeSessionIdentity.owned(organizationID: "org-a", accountID: nil)
        let aUser = ClaudeSessionIdentity.owned(organizationID: "org-a", accountID: "user-a")
        XCTAssertEqual(a.combined(with: aUser), aUser)
        XCTAssertEqual(aUser.combined(with: .unattributed), aUser)
        XCTAssertEqual(ClaudeSessionIdentity.unattributed.combined(with: .unattributed), .unattributed)
        XCTAssertEqual(aUser.combined(with: .owned(organizationID: "org-b", accountID: nil)), .conflicted)
        XCTAssertEqual(aUser.combined(with: .owned(organizationID: "org-a", accountID: "user-b")), .conflicted)
        XCTAssertEqual(ClaudeSessionIdentity.conflicted.combined(with: aUser), .conflicted)
    }

    func testAnOwnerAddedToAGrowingLogStillCounts() async throws {
        let reads = Reads()
        let scanner = scanner(reads: reads)
        let owned = await scanner.scan(pricing: pricing)
        XCTAssertEqual(owned?.series.daily.first?.totalTokens, 15)

        try append(String(orgB.prefix(10)))
        let halfWritten = await scanner.scan(pricing: pricing)
        XCTAssertEqual(halfWritten?.series.daily.first?.totalTokens, 15, "a half-written line is no owner yet")

        try append(String(orgB.dropFirst(10)) + "\n")
        let conflicted = await scanner.scan(pricing: pricing)
        XCTAssertNil(conflicted, "a second owner added later makes the session conflicted")
    }

    func testARewrittenLogIsSearchedAgainInFull() async throws {
        let reads = Reads()
        let scanner = scanner(reads: reads)
        _ = await scanner.scan(pricing: pricing)
        let usage = ClaudeLogFixture.usageLine(
            timestamp: OpenUsageISO8601.string(from: Date()), input: 10, output: 5, costUSD: 0.25
        )
        try (orgB + "\n" + usage + "\n" + String(repeating: " ", count: 200) + "\n")
            .write(to: sessionURL, atomically: true, encoding: .utf8)
        let rewritten = await scanner.scan(pricing: pricing)
        XCTAssertNil(rewritten, "the rewritten log belongs to org-b only")
    }

    func testALaunchReadsNoUnchangedLogAgain() async throws {
        let firstReads = Reads()
        let first = await scanner(reads: firstReads).scan(pricing: pricing)
        XCTAssertEqual(first?.series.daily.first?.totalTokens, 15)
        XCTAssertEqual(firstReads.value, 1)

        let relaunchReads = Reads()
        let relaunched = await scanner(reads: relaunchReads).scan(pricing: pricing)
        XCTAssertEqual(relaunched?.series.daily.first?.totalTokens, 15)
        XCTAssertEqual(relaunchReads.value, 0)
    }

    func testAnUnfinishedLastLineCountsOnlyUntilItChanges() async throws {
        let usage = ClaudeLogFixture.usageLine(
            timestamp: OpenUsageISO8601.string(from: Date()), input: 10, output: 5, costUSD: 0.25
        )
        try (orgA + "\n" + usage + "\n" + orgB).write(to: sessionURL, atomically: true, encoding: .utf8)
        let reads = Reads()
        let scanner = scanner(reads: reads)
        let conflicted = await scanner.scan(pricing: pricing)
        XCTAssertNil(conflicted, "the unfinished line names org-b for now")

        try (orgA + "\n" + usage + "\n" + orgA + "\n").write(to: sessionURL, atomically: true, encoding: .utf8)
        let owned = await scanner.scan(pricing: pricing)
        XCTAssertEqual(owned?.series.daily.first?.totalTokens, 15, "the rewritten last line leaves no conflict behind")
    }

    func testTheCacheKeepsAHashNotTheLogsBytes() async throws {
        _ = await scanner(reads: Reads()).scan(pricing: pricing)
        let saved = try String(contentsOf: cacheDirectory.appendingPathComponent("claude-session-ownership.json"), encoding: .utf8)
        let rawTail = Data(try Data(contentsOf: sessionURL).suffix(ClaudeSessionOwnershipCache.tailLength)).base64EncodedString()
        XCTAssertFalse(saved.contains(rawTail))
        XCTAssertTrue(saved.contains("tailDigest"))
    }

    func testAnOldParentLogUsedByARecentSubagentIsNotReadAgainAfterALaunch() async throws {
        let usage = ClaudeLogFixture.usageLine(
            timestamp: OpenUsageISO8601.string(from: Date()), input: 10, output: 5, costUSD: 0.25
        )
        try orgA.write(to: sessionURL, atomically: true, encoding: .utf8)
        let subagents = home.appendingPathComponent(".claude/projects/workspace/session/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try usage.write(to: subagents.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60 * 86_400)],
                                              ofItemAtPath: sessionURL.path)
        let firstReads = Reads()
        let first = await scanner(reads: firstReads).scan(pricing: pricing)
        XCTAssertEqual(first?.series.daily.first?.totalTokens, 15)
        XCTAssertEqual(firstReads.value, 1)

        let relaunchReads = Reads()
        let relaunched = await scanner(reads: relaunchReads).scan(pricing: pricing)
        XCTAssertEqual(relaunched?.series.daily.first?.totalTokens, 15)
        XCTAssertEqual(relaunchReads.value, 0)
    }
}
