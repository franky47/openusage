import XCTest

final class ImportUsageLogScriptTests: XCTestCase {
    private var directory: URL!
    private var history: URL { directory.appendingPathComponent("history") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testABadLogArgumentPrintsTheUsageAndCreatesNothing() throws {
        let missing = directory.appendingPathComponent("missing.log").path
        for log in ["--help", "-h", "-", "", missing, directory.path] {
            try assertRejected([log, history.path])
        }
    }

    func testAnOptionInPlaceOfTheHistoryFolderIsRejected() throws {
        let log = directory.appendingPathComponent("usage.log")
        try Data("2026-12-21T20:21:25Z codex/weekly: 30% used at 2026-12-27T13:49:28Z\n".utf8).write(to: log)
        try assertRejected([log.path, "--help"])
    }

    func testAMissingDefaultLogIsRejected() throws {
        try assertRejected([])
    }

    private func assertRejected(
        _ arguments: [String], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("script/import_usage_log.sh")
        let before = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        process.currentDirectoryURL = directory
        process.environment = ["HOME": directory.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        XCTAssertNotEqual(process.terminationStatus, 0, "\(arguments)", file: file, line: line)
        XCTAssertTrue(message.contains("Usage: "), "\(arguments): \(message)", file: file, line: line)
        XCTAssertEqual(
            try FileManager.default.subpathsOfDirectory(atPath: directory.path), before,
            "\(arguments)", file: file, line: line
        )
    }
}
