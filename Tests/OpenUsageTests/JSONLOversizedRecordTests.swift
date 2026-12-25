import Foundation
import XCTest
@testable import OpenUsage

/// A record over the size limit is skipped. Only one that may carry usage counts toward the
/// "spend may be incomplete" warning: big tool outputs used to set it off on every refresh.
final class JSONLOversizedRecordTests: XCTestCase {
    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenUsageTests.Oversized.\(UUID().uuidString).jsonl")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file)
    }

    private func oversized(_ head: String, _ tail: String) -> String {
        head + String(repeating: "x", count: JSONLStreamingReader.maximumRecordBytes + 10) + tail
    }

    private func count(_ lines: [String], matters: @escaping @Sendable (Data) -> Bool) throws -> Int {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        let result: JSONLStreamingReader.Result<Int, JSONLStatelessParserState> = try JSONLStreamingReader.read(
            path: file.path, initialState: JSONLStatelessParserState(),
            parse: { _, _ in [] }, oversizedRecordMatters: matters
        )
        return result.oversizedRecordCount
    }

    func testOnlyOversizedRecordsThatMatterAreCounted() throws {
        let lines = [
            oversized(#"{"type":"response_item","payload":{"type":"custom_tool_call_output","#, "}}"),
            "{}",
            oversized(#"{"type":"turn_context","payload":{"#, "}}")
        ]
        XCTAssertEqual(try count(lines) { CodexLogFileParser.mayBeUsed($0) }, 1)
        XCTAssertEqual(try count(lines) { _ in true }, 2, "other parsers still count every oversized record")
    }

    private let usageMarker = Data(#""usage":{"#.utf8)

    func testAMarkerAnywhereInTheRecordReachesTheRule() throws {
        let middle = String(repeating: "y", count: JSONLStreamingReader.maximumRecordBytes / 2)
        let lines = [
            oversized(#"{"message":{"content":""#, #"","usage":{"input_tokens":1}}}"#),
            oversized(#"{"message":{"usage":{"input_tokens":1},"content":""# + middle, #""}}"#),
            oversized(#"{"message":{"content":""#, #""},"type":"user"}"#)
        ]
        let marker = usageMarker
        XCTAssertEqual(try count(lines) { $0.range(of: marker) != nil }, 2)
    }

    func testAMarkerSplitAcrossTwoReadsIsFound() throws {
        let before = String(repeating: "z", count: JSONLStreamingReader.maximumRecordBytes + JSONLStreamingReader.readChunkBytes - 4)
        let marker = usageMarker
        XCTAssertEqual(try count([before + #""usage":{"a":1}"#]) { $0.range(of: marker) != nil }, 1)
    }

    func testCodexReadsTheTypesItUses() {
        XCTAssertTrue(CodexLogFileParser.mayBeUsed(Data(#"{"timestamp":"x","type":"event_msg","payload":{"type":"token_count"}"#.utf8)))
        XCTAssertTrue(CodexLogFileParser.mayBeUsed(Data(#"{"type":"session_meta","payload":{}"#.utf8)))
        XCTAssertFalse(CodexLogFileParser.mayBeUsed(Data(#"{"type":"compacted","payload":{"message":"#.utf8)))
    }
}
