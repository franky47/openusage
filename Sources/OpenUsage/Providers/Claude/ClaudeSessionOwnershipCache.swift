import Foundation

/// Who owns each Claude session log, kept between launches. Finding out means searching the whole
/// log, and a month of logs can run to many gigabytes, so each launch used to reread all of them.
struct ClaudeSessionOwnershipCache: Sendable {
    /// One log's identity, and how far it was searched: a log that only grew is searched from there.
    struct Record: Codable, Sendable, Equatable {
        var size: Int
        var mtime: Date
        /// The bytes up to the end of the last whole line searched.
        var searchedBytes: Int
        /// A hash of the bytes just before `searchedBytes`, to tell a grown log from a rewritten one.
        /// A hash, not the bytes: they can be conversation text, which this cache must not keep.
        var tailDigest: Data
        /// The identity of the whole lines up to `searchedBytes`.
        var identity: ClaudeSessionIdentity
        /// That identity with the unfinished last line at `size`, which can still change.
        var currentIdentity: ClaudeSessionIdentity
    }

    private struct Document: Codable {
        var version: Int
        var records: [String: Record]
    }

    private static let version = 2
    static let tailLength = 64

    /// None keeps the records in memory only.
    let fileURL: URL?

    /// Under XCTest, records stay in memory: tests must not share them or touch the user's cache.
    static let shared = ClaudeSessionOwnershipCache(
        fileURL: NSClassFromString("XCTestCase") != nil
            ? nil
            : JSONLScanCachePaths.defaultDirectory.appendingPathComponent("claude-session-ownership.json")
    )

    func load() -> [String: Record] {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        do {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: fileURL))
            guard document.version == Self.version else { return [:] }
            return document.records
        } catch {
            AppLog.warn(LogTag.plugin("claude"), "Claude session ownership cache unreadable; rebuilding: \(error)")
            return [:]
        }
    }

    func save(_ records: [String: Record]) {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try JSONEncoder().encode(Document(version: Self.version, records: records))
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            AppLog.warn(LogTag.plugin("claude"), "Could not save the Claude session ownership cache: \(error)")
        }
    }
}
