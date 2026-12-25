import XCTest
@testable import OpenUsage

/// Tests log through `AppLog` like the app does. Their lines must never land in the user's real log,
/// where they read as real refreshes and pushes from the running app.
final class AppLogDefaultSinkTests: XCTestCase {
    func testUnderTestsTheDefaultSinkIsNotTheUsersLogFile() {
        XCTAssertNotEqual(AppLog.defaultSink.fileURL, LogFile.url)
        XCTAssertTrue(AppLog.defaultSink.fileURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }
}
