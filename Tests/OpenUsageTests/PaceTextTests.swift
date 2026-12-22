import SwiftUI
import XCTest
@testable import OpenUsage

final class PaceTextTests: XCTestCase {
    private let now = utc("2026-12-24T04:00:00Z")

    private func weekly(used: Double = 0, resetsAt: String? = "2026-12-29T04:00:00Z") -> WidgetData {
        var data = WidgetData(title: "Weekly", icon: .providerMark("claude"), kind: .percent, used: used, limit: 100)
        data.resetsAt = resetsAt.map { utc($0) }
        data.periodDurationMs = MetricPeriod.weekMs
        return data
    }

    /// For views, which read the real clock.
    private let farReset = OpenUsageISO8601.string(from: Date(timeIntervalSinceNow: 3 * 24 * 60 * 60))

    func testALimitWithAWindowHasAPace() {
        XCTAssertEqual(weekly().paceText(at: now), "pace 29%")
        XCTAssertEqual(weekly(used: 80).paceText(at: now), "pace 29%")
    }

    func testThePaceFollowsThePlan() throws {
        var data = weekly()
        let input = PacePlannerFixture.claudeInput(
            now: "2026-12-24T04:00:00Z", resets: [PacePlannerFixture.weekly("2026-12-25T07:59:00Z")]
        )
        data.plannedPace = try XCTUnwrap(PlannedPace(input: input, resource: "weekly", data: data))

        XCTAssertEqual(data.paceText(at: now), "pace 64%")
        XCTAssertEqual(data.paceHistoryGraph(resource: "weekly", records: [], now: now)?.summary, "0% used, pace 64%")
    }

    func testNoRunningWindowMeansNoPaceAndNoGraph() {
        var noData = weekly()
        noData.hasData = false
        var notStarted = weekly()
        notStarted.sessionStartSignal = .zeroUsage

        for data in [weekly(resetsAt: nil), weekly(resetsAt: "2026-12-24T03:00:00Z"), noData, notStarted] {
            XCTAssertNil(data.paceText(at: now))
            XCTAssertNil(data.paceHistoryGraph(resource: "weekly", records: [], now: now))
        }
    }

    func testTheGraphShowsUsedAsAShareOfTheLimit() {
        var data = weekly(used: 5)
        data.limit = 20

        XCTAssertEqual(data.paceHistoryGraph(resource: nil, records: [], now: now)?.summary, "25% used, pace 29%")
    }

    @MainActor
    func testReduceMotionBuildsNoGraphWhileThePopoverIsClosed() {
        var builds = 0
        let text = WidgetRowPaceText(data: weekly(used: 5, resetsAt: farReset), state: .level(.normal), history: {
            builds += 1
            return nil
        })
        let host = NSHostingView(rootView: text.environment(\.reduceAnimations, true))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 20)
        host.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(host.fittingSize.width, 0)
        XCTAssertEqual(builds, 0)
    }

    @MainActor
    func testThePopoverIs440PointsWide() throws {
        let graph = try XCTUnwrap(weekly(used: 5).paceHistoryGraph(resource: "weekly", records: [], now: now))
        let renderer = ImageRenderer(content: PaceHistoryDetail(title: "Weekly", graph: graph))
        renderer.scale = 1

        XCTAssertEqual(try XCTUnwrap(renderer.cgImage).width, 440)
    }
}
