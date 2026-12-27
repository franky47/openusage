import XCTest
@testable import OpenUsage

final class PaceHistoryGraphTests: XCTestCase {
    private typealias Fixture = PacePlannerFixture
    private typealias Point = PacePlanner.LinePoint

    private let now = "2026-12-23T04:00:00Z"
    private let window = PacePlanner.Window(resetsAt: utc("2026-12-29T04:00:00Z"), period: Fixture.week)

    // MARK: - Span

    func testNowIsInTheCenterWithOnePeriodOnEachSide() throws {
        let graph = try claudeGraph()

        XCTAssertEqual(graph.span, utc("2026-12-16T04:00:00Z")...utc("2026-12-30T04:00:00Z"))
        XCTAssertEqual(graph.windowStarts, [utc("2026-12-22T04:00:00Z"), utc("2026-12-29T04:00:00Z")])
    }

    func testAResetMoreThanOnePeriodAwayWidensBothSides() throws {
        let month = PacePlanner.Window(resetsAt: utc("2027-01-23T04:00:00Z"), period: 30 * 24 * 60 * 60)
        let graph = PaceHistoryGraph(
            resource: "premiumCredits", used: 0, window: month,
            plan: try XCTUnwrap(PacePlanner.LimitPlan(plainWindow: month, at: utc(now))),
            records: [], now: utc(now), calendar: Fixture.paris
        )

        XCTAssertEqual(graph.span, utc("2026-11-22T04:00:00Z")...utc("2027-01-23T04:00:00Z"))
    }

    func testAWindowFromLongAgoStaysOut() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-14T09:00:00Z", used: 10, resetsAt: "2026-12-16T03:00:00Z")
        ])

        XCTAssertEqual(graph.pace.first?.first?.time, utc("2026-12-22T04:00:00Z"))
        XCTAssertEqual(graph.used, [])
    }

    // MARK: - Used

    func testTheUsedLineStepsAndEndsAtTheCurrentReading() throws {
        let graph = try claudeGraph(used: 14, records: [
            reading("2026-12-23T03:00:00Z", used: 10),
            reading("2026-12-23T03:30:00Z", used: 12)
        ])

        assertSegments(graph.used, [[
            ("2026-12-23T03:00:00Z", 10), ("2026-12-23T03:30:00Z", 10), ("2026-12-23T03:30:00Z", 12),
            ("2026-12-23T04:00:00Z", 12), ("2026-12-23T04:00:00Z", 14)
        ]])
    }

    func testAGapOfMoreThan45MinutesBreaksTheUsedLine() throws {
        let graph = try claudeGraph(used: 12, records: [
            reading("2026-12-23T00:00:00Z", used: 10),
            reading("2026-12-23T00:45:00Z", used: 10),
            reading("2026-12-23T01:30:01Z", used: 12),
            reading("2026-12-23T02:00:00Z", used: 12)
        ])

        assertSegments(graph.used, [
            [("2026-12-23T00:00:00Z", 10), ("2026-12-23T00:45:00Z", 10)],
            [("2026-12-23T01:30:01Z", 12), ("2026-12-23T02:00:00Z", 12)]
        ])
    }

    func testTheUsedLineStartsAtTheEdgeWhenAReadingCameJustBefore() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-16T03:50:00Z", used: 70), reading("2026-12-16T04:20:00Z", used: 90)
        ])

        assertSegments(graph.used, [[
            ("2026-12-16T04:00:00Z", 70), ("2026-12-16T04:20:00Z", 70), ("2026-12-16T04:20:00Z", 90)
        ]])
    }

    func testUsedIsAShareOfTheLimitAndStaysOnTheGraph() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-20T00:00:00Z", used: 25, limit: 50),
            reading("2026-12-21T00:00:00Z", used: 60, limit: 50)
        ])

        XCTAssertEqual(graph.used.map { $0.map(\.value) }, [[50], [100]])
    }

    func testOtherLimitsStayOut() throws {
        let graph = try claudeGraph(records: [reading("2026-12-23T03:30:00Z", used: 12, resource: "fable")])

        XCTAssertEqual(graph.used, [])
    }

    // MARK: - Pace

    func testThePlainLineClimbsOncePerWindow() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-18T16:00:00Z", used: 10, resetsAt: "2026-12-22T04:00:00Z", pace: 50)
        ])

        assertSegments(graph.pace, [
            [("2026-12-16T04:00:00Z", 14.286), ("2026-12-18T16:00:00Z", 50), ("2026-12-22T04:00:00Z", 100)],
            [("2026-12-22T04:00:00Z", 0), (now, 14.286), ("2026-12-29T04:00:00Z", 100)],
            [("2026-12-29T04:00:00Z", 0), ("2026-12-30T04:00:00Z", 14.286)]
        ])
        XCTAssertEqual(graph.doubleQuotas, [])
    }

    func testTheLastWindowStaysEmptyWithoutHistory() throws {
        XCTAssertEqual(try claudeGraph().pace.first?.first?.time, utc("2026-12-22T04:00:00Z"))
    }

    func testThePastKeepsTheRecordedPace() throws {
        let graph = try claudeGraph(now: "2026-12-26T04:00:00Z", records: [
            reading("2026-12-25T07:00:00Z", used: 50, pace: 100),
            reading("2026-12-25T07:58:00Z", used: 50, pace: 100),
            reading("2026-12-25T08:28:00Z", used: 50, pace: 45.5)
        ])

        assertSegments(Array(graph.pace.prefix(2)), [
            [("2026-12-22T04:00:00Z", 0), ("2026-12-25T07:00:00Z", 100), ("2026-12-25T07:58:00Z", 100)],
            [("2026-12-25T08:28:00Z", 45.5), ("2026-12-26T04:00:00Z", 57.143), ("2026-12-29T04:00:00Z", 100)]
        ])
    }

    func testAUsedResetRestartsTheLineAtTheTimeOfUse() throws {
        let use = "2026-12-24T10:00:00Z"
        let anchors: [(value: Double, used: Double)] = [(71.4, 100), (0, 0)]
        let graph = try claudeGraph(
            now: "2026-12-24T12:00:00Z",
            anchors: anchors.map { .init(time: utc(use), value: $0.value, used: $0.used) },
            records: anchors.map {
                .anchor(.init(at: utc(use), cardID: "claude", resource: "weekly", value: $0.value, used: $0.used))
            } + [
                reading("2026-12-24T10:03:00Z", used: 100, pace: 71.5),
                reading("2026-12-24T11:00:00Z", used: 0, pace: 0.877),
                .resetUsed(.init(at: utc(use), cardID: "claude", itemID: nil, resources: ["weekly", "fable"]))
            ]
        )

        assertSegments(Array(graph.pace.prefix(2)), [
            [("2026-12-22T04:00:00Z", 0), (use, 71.4)],
            [(use, 0), ("2026-12-24T11:00:00Z", 0.877), ("2026-12-24T12:00:00Z", 1.754), ("2026-12-29T04:00:00Z", 100)]
        ])
        XCTAssertEqual(graph.bankedResets, [.init(time: utc(use), use: .used)])
    }

    func testReadingsFromBeforeAWindowThatGotShorterStayOutOfItsLine() throws {
        var input = Fixture.claudeInput(now: "2026-12-26T04:00:00Z")
        input.limits[.weekly]?.window = .init(resetsAt: window.resetsAt, period: 5.0 * 24 * 60 * 60)
        let graph = try graph(input, cardID: "claude", records: [
            reading("2026-12-23T04:00:00Z", used: 10, pace: 60),
            reading("2026-12-25T04:00:00Z", used: 20, pace: 60)
        ])

        assertSegments(graph.pace, [
            [("2026-12-24T04:00:00Z", 0), ("2026-12-25T04:00:00Z", 60)],
            [("2026-12-26T04:00:00Z", 40), ("2026-12-29T04:00:00Z", 100)],
            [("2026-12-29T04:00:00Z", 0), ("2026-12-31T04:00:00Z", 40)]
        ])
    }

    // MARK: - Planned resets

    func testAPlannedClaudeResetGivesTwoQuotasInOneWindow() throws {
        let target = "2026-12-25T07:29:00Z"
        let graph = try claudeGraph(resets: [Fixture.weekly("2026-12-25T07:59:00Z")])

        assertSegments(graph.pace, [
            [("2026-12-22T04:00:00Z", 0), (now, 31.795), (target, 100)],
            [(target, 0), ("2026-12-29T04:00:00Z", 100)],
            [("2026-12-29T04:00:00Z", 0), ("2026-12-30T04:00:00Z", 14.286)]
        ])
        XCTAssertEqual(graph.bankedResets, [.init(time: utc(target), use: .planned)])
        XCTAssertEqual(graph.doubleQuotas, [utc("2026-12-22T04:00:00Z")])
    }

    func testAPlannedCodexCreditStartsTheNextWindow() throws {
        let target = "2026-12-25T21:00:00Z"
        let input = Fixture.codexInput(
            now: "2026-12-21T20:21:25Z", resets: [Fixture.credit("2026-12-26T06:14:08Z")]
        )
        let graph = try graph(input, cardID: "codex", records: [])

        assertSegments(graph.pace, [
            [("2026-12-20T13:49:28Z", 0), ("2026-12-21T20:21:25Z", 24.008), (target, 100)],
            [(target, 0), ("2026-12-28T20:21:25Z", 42.474)]
        ])
        XCTAssertEqual(graph.windowStarts, [utc("2026-12-20T13:49:28Z")], "the banked reset marks that start")
        XCTAssertEqual(graph.bankedResets, [.init(time: utc(target), use: .planned)])
        XCTAssertEqual(graph.doubleQuotas, [])
    }

    /// The planner plans a missed reset again in the next window, if it is still valid there.
    func testAResetPlannedAgainShowsItsNextTargetOnly() throws {
        let graph = try claudeGraph(now: "2026-12-28T04:00:00Z", resets: [Fixture.weekly("2027-01-01T07:59:00Z")])

        XCTAssertEqual(graph.bankedResets, [.init(time: utc("2027-01-01T07:29:00Z"), use: .planned)])
    }

    func testAFableOnlyResetIsNotTwoWeeklyQuotas() throws {
        let resets = [Fixture.fableOnly("2026-12-28T21:00:00Z")]

        XCTAssertEqual(try claudeGraph(resets: resets).doubleQuotas, [])
        XCTAssertEqual(try claudeGraph(limit: .fable, resets: resets).doubleQuotas.count, 1)
    }

    // MARK: - Used resets and windows that end early

    func testAUsedCodexCreditEndsTheLastWindowEarly() throws {
        let use = "2026-12-19T21:55:00Z"
        let graph = try graph(
            Fixture.codexInput(now: "2026-12-21T20:21:25Z", resets: []), cardID: "codex",
            records: [
                reading("2026-12-19T21:42:28Z", used: 96, resetsAt: "2026-12-21T21:42:28Z", pace: 71.429),
                .resetUsed(.init(at: utc(use), cardID: "codex", itemID: "credit", resources: ["weekly"])),
                reading("2026-12-19T22:00:00Z", used: 0, resetsAt: "2026-12-26T21:55:00Z"),
                reading("2026-12-21T20:21:25Z", used: 18, resetsAt: "2026-12-27T13:49:28Z")
            ]
        )

        assertSegments([graph.pace[0]], [[("2026-12-14T21:42:28Z", 0), ("2026-12-19T21:42:28Z", 71.429)]])
        XCTAssertEqual(graph.windowStarts, [
            utc("2026-12-14T21:42:28Z"), utc("2026-12-20T13:49:28Z"), utc("2026-12-27T13:49:28Z")
        ])
        XCTAssertEqual(graph.bankedResets, [.init(time: utc(use), use: .used)])
    }

    func testEveryPastWindowInViewHasItsPaceLine() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-17T04:00:00Z", used: 90, resetsAt: "2026-12-20T16:00:00Z"),
            reading("2026-12-18T04:00:00Z", used: 5, resetsAt: "2026-12-24T16:00:00Z"),
            reading("2026-12-19T04:00:00Z", used: 80, resetsAt: "2026-12-24T16:00:00Z"),
            reading("2026-12-22T05:00:00Z", used: 1)
        ])

        assertSegments(Array(graph.pace.prefix(2)), [
            [("2026-12-16T04:00:00Z", 35.714), ("2026-12-17T04:00:00Z", 50)],
            [("2026-12-17T16:00:00Z", 0), ("2026-12-18T04:00:00Z", 7.143), ("2026-12-19T04:00:00Z", 21.429)]
        ])
        XCTAssertEqual(graph.windowStarts, [
            utc("2026-12-17T16:00:00Z"), utc("2026-12-22T04:00:00Z"), utc("2026-12-29T04:00:00Z")
        ])
    }

    func testAPlanChangeInThisWindowStaysOutOfAWindowThatEndedEarly() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-19T04:00:00Z", used: 80, resetsAt: "2026-12-24T00:00:00Z"),
            reading("2026-12-22T05:00:00Z", used: 1),
            .anchor(.init(at: utc("2026-12-22T16:00:00Z"), cardID: "claude", resource: "weekly", value: 40, used: 1))
        ])

        assertSegments(Array(graph.pace.prefix(1)), [
            [("2026-12-17T00:00:00Z", 0), ("2026-12-19T04:00:00Z", 30.952)]
        ])
    }

    func testAResetTimeThatSlidesGivesOnePastWindow() throws {
        let graph = try claudeGraph(records: [
            reading("2026-12-20T04:00:00Z", used: 30, resetsAt: "2026-12-22T04:00:00Z"),
            reading("2026-12-20T16:00:00Z", used: 30, resetsAt: "2026-12-22T16:00:00Z"),
            reading("2026-12-21T04:00:00Z", used: 30, resetsAt: "2026-12-23T04:00:00Z"),
            reading("2026-12-22T05:00:00Z", used: 1)
        ])

        XCTAssertEqual(graph.windowStarts, [utc("2026-12-22T04:00:00Z"), utc("2026-12-29T04:00:00Z")])
        XCTAssertEqual(graph.pace.count, 3)
    }

    func testAClaudeResetKeepsTheWindowStartNextToIt() throws {
        let use = "2026-12-22T05:00:00Z"
        let graph = try claudeGraph(records: [
            .resetUsed(.init(at: utc(use), cardID: "claude", itemID: nil, resources: ["weekly", "fable"]))
        ])

        XCTAssertEqual(graph.bankedResets, [.init(time: utc(use), use: .used)])
        XCTAssertEqual(graph.windowStarts, [utc("2026-12-22T04:00:00Z"), utc("2026-12-29T04:00:00Z")])
    }

    func testAUsedCodexCreditMarksTheWindowItStarted() throws {
        let graph = try graph(
            Fixture.codexInput(now: "2026-12-21T20:21:25Z", resets: []), cardID: "codex",
            records: [
                .resetUsed(.init(
                    at: utc("2026-12-20T13:55:00Z"), cardID: "codex", itemID: "credit", resources: ["weekly"]
                ))
            ]
        )

        XCTAssertEqual(graph.windowStarts, [utc("2026-12-27T13:49:28Z")])
    }

    func testAPlannedCodexCreditKeepsTheStartOfTheWindowItEnds() throws {
        let graph = try graph(
            Fixture.codexInput(now: "2026-12-20T14:00:00Z", resets: [Fixture.credit("2026-12-20T15:20:00Z")]),
            cardID: "codex", records: []
        )

        XCTAssertEqual(graph.bankedResets, [.init(time: utc("2026-12-20T14:50:00Z"), use: .planned)])
        XCTAssertEqual(graph.windowStarts, [utc("2026-12-20T13:49:28Z")])
    }

    func testAUsedResetOfOtherLimitsStaysOut() throws {
        let graph = try claudeGraph(records: [
            .resetUsed(.init(at: utc("2026-12-20T10:00:00Z"), cardID: "claude", itemID: nil, resources: ["fable"]))
        ])

        XCTAssertEqual(graph.bankedResets, [])
    }

    func testAWindowThatDidNotStartHasNoPaceLine() throws {
        let now = utc(now)
        let window = PacePlanner.Window(resetsAt: now.addingTimeInterval(Fixture.week), period: Fixture.week)
        let graph = PaceHistoryGraph(
            resource: "weekly", used: 0, window: window,
            plan: try XCTUnwrap(PacePlanner.LimitPlan(plainWindow: window, at: now)),
            records: [reading(self.now, used: 0, resetsAt: "2026-12-30T04:00:00Z", pace: 0)],
            now: now, calendar: Fixture.paris
        )

        XCTAssertEqual(graph.pace, [])
        XCTAssertEqual(graph.windowStarts, [])
    }

    // MARK: - Projection

    func testTheProjectionRunsFromNowToTheWindowReset() throws {
        let graph = try claudeGraph(used: 12, records: [
            reading("2026-12-22T04:00:00Z", used: 0), reading("2026-12-22T16:00:00Z", used: 6)
        ])
        let projection = try XCTUnwrap(graph.projection)

        XCTAssertEqual(projection.ratePerDay, 12, accuracy: 0.001)
        XCTAssertEqual(projection.end.time, utc("2026-12-29T04:00:00Z"))
        XCTAssertEqual(projection.end.value, 84, accuracy: 0.001)
    }

    func testTheProjectionEndsAtThePlannedReset() throws {
        let graph = try claudeGraph(used: 12, resets: [Fixture.weekly("2026-12-25T07:59:00Z")], records: [
            reading("2026-12-22T04:00:00Z", used: 0)
        ])

        XCTAssertEqual(graph.projection?.end.time, graph.bankedResets.first { $0.use == .planned }?.time)
    }

    func testTheProjectionCountsOnlyItsOwnLimit() throws {
        let graph = try claudeGraph(used: 12, records: [reading("2026-12-22T04:00:00Z", used: 0, resource: "fable")])

        XCTAssertNil(graph.projection)
    }

    func testTheProjectionCountsOnlyReadingsOfThisWindow() throws {
        let graph = try claudeGraph(used: 12, records: [
            reading("2026-12-22T04:00:00Z", used: 0, resetsAt: "2026-12-22T04:00:00Z"),
            reading("2026-12-22T16:00:00Z", used: 6, resetsAt: nil)
        ])

        XCTAssertEqual(graph.projection?.ratePerDay ?? 0, 12, accuracy: 0.001)
        XCTAssertNil(try claudeGraph(used: 12, records: [
            reading("2026-12-22T04:00:00Z", used: 0, resetsAt: "2026-12-22T04:00:00Z")
        ]).projection)
    }

    func testTheProjectionLabels() {
        let target = utc("2026-12-29T04:00:00Z")
        let left = PaceProjection(
            readings: [.init(time: utc("2026-12-22T04:00:00Z"), value: 0)],
            used: .init(time: utc(now), value: 9), windowStart: utc("2026-12-22T04:00:00Z"), target: target
        )
        let full = PaceProjection(
            readings: [.init(time: utc("2026-12-22T04:00:00Z"), value: 0)],
            used: .init(time: utc(now), value: 60), windowStart: utc("2026-12-22T04:00:00Z"), target: target
        )

        XCTAssertEqual(left.map(PaceHistoryGraph.label), "63%")
        XCTAssertEqual(full.map(PaceHistoryGraph.label), "100% \(endLabel(utc("2026-12-23T20:00:00Z")))")
    }

    private func endLabel(_ time: Date) -> String {
        "\(time.formatted(.dateTime.weekday(.abbreviated))) \(TimeFormatSetting.current.shortTime(time))"
    }

    // MARK: - Text

    func testTheSummaryIsUsedAndPace() throws {
        XCTAssertEqual(try claudeGraph(used: 12.6).summary, "13% used, pace 14%")
    }

    func testOnlyAPlannedResetHasALabel() {
        let target = utc("2026-12-25T07:29:00Z")
        let weekday = target.formatted(.dateTime.weekday(.abbreviated))
        let time = TimeFormatSetting.current.shortTime(target)

        XCTAssertEqual(PaceHistoryGraph.BankedReset(time: target, use: .planned).label, "use by \(weekday) \(time)")
        XCTAssertNil(PaceHistoryGraph.BankedReset(time: target, use: .used).label)
    }

    func testTicksAreNoonOnLongSpansAndFullHoursOnShortOnes() throws {
        XCTAssertEqual(try claudeGraph().ticks, [
            utc("2026-12-17T11:00:00Z"), utc("2026-12-21T11:00:00Z"),
            utc("2026-12-24T11:00:00Z"), utc("2026-12-28T11:00:00Z")
        ])

        let session = PacePlanner.Window(resetsAt: utc("2026-12-23T07:00:00Z"), period: 5 * 60 * 60)
        let graph = PaceHistoryGraph(
            resource: "session", used: 0, window: session,
            plan: try XCTUnwrap(PacePlanner.LimitPlan(plainWindow: session, at: utc(now))),
            records: [], now: utc(now), calendar: Fixture.paris
        )
        XCTAssertEqual(graph.ticks, [
            utc("2026-12-23T00:00:00Z"), utc("2026-12-23T02:00:00Z"),
            utc("2026-12-23T05:00:00Z"), utc("2026-12-23T07:00:00Z")
        ])
    }

    func testADailyLimitHasDatesOnItsTicks() throws {
        let day = PacePlanner.Window(resetsAt: utc("2026-12-23T16:00:00Z"), period: 24 * 60 * 60)
        let graph = PaceHistoryGraph(
            resource: "daily", used: 0, window: day,
            plan: try XCTUnwrap(PacePlanner.LimitPlan(plainWindow: day, at: utc(now))),
            records: [], now: utc(now), calendar: Fixture.paris
        )

        XCTAssertEqual(graph.ticks, [utc("2026-12-22T11:00:00Z"), utc("2026-12-23T11:00:00Z")])
        XCTAssertEqual(graph.ticks.map(graph.tickLabel), graph.ticks.map(Formatters.monthDayLabel))
    }

    // MARK: - Label placement

    func testAResetInTheNextWindowKeepsItsLabel() throws {
        try assertResetLabelsFit(
            claudeGraph(now: "2026-12-28T04:00:00Z", resets: [Fixture.weekly("2027-01-01T07:59:00Z")]), count: 1
        )
    }

    func testTwoPlannedResetsKeepTheirLabels() throws {
        try assertResetLabelsFit(
            claudeGraph(now: "2026-12-25T10:00:00Z", resets: [
                Fixture.weekly("2026-12-26T07:59:00Z"), Fixture.weekly("2027-01-01T07:59:00Z", id: "weekly#2")
            ]),
            count: 2
        )
    }

    private func assertResetLabelsFit(
        _ graph: PaceHistoryGraph, count: Int, file: StaticString = #filePath, line: UInt = #line
    ) {
        let bounds: ClosedRange<CGFloat> = 32...412
        let length = graph.span.upperBound.timeIntervalSince(graph.span.lowerBound)
        let lines = graph.bankedResets.map {
            32 + 380 * CGFloat($0.time.timeIntervalSince(graph.span.lowerBound) / length)
        }
        let labels = PaceHistoryLabels.resets(
            at: lines, widths: lines.map { _ in 95 }, in: bounds, gap: 3
        ).compactMap { $0 }

        XCTAssertEqual(labels.count, count, file: file, line: line)
        XCTAssertTrue(
            labels.allSatisfy { bounds.contains($0.lowerBound) && bounds.contains($0.upperBound) },
            file: file, line: line
        )
        XCTAssertTrue(
            zip(labels, labels.dropFirst()).allSatisfy { $1.lowerBound - $0.upperBound >= 3 }, file: file, line: line
        )
    }

    // MARK: - Fixtures

    private func claudeGraph(
        now: String? = nil, used: Double = 0, limit: PacePlanner.LimitID = .weekly,
        resets: [PacePlanner.ResetItem] = [], anchors: [PacePlanner.Anchor] = [],
        records: [UsageHistoryRecord] = []
    ) throws -> PaceHistoryGraph {
        var input = Fixture.claudeInput(now: now ?? self.now, used: used, resets: resets)
        input.limits[limit]?.anchors = anchors
        return try graph(input, limit: limit, cardID: "claude", records: records)
    }

    private func graph(
        _ input: PacePlanner.Input, limit: PacePlanner.LimitID = .weekly, cardID: String,
        records: [UsageHistoryRecord]
    ) throws -> PaceHistoryGraph {
        let reported = try XCTUnwrap(input.limits[limit])
        return PaceHistoryGraph(
            resource: limit.rawValue, used: reported.used, window: reported.window,
            plan: try XCTUnwrap(PacePlanner.plan(input)[limit]),
            records: records, now: input.now, calendar: input.calendar
        )
    }

    private func reading(
        _ at: String, used: Double, limit: Double = 100, resetsAt: String? = "2026-12-29T04:00:00Z",
        pace: Double? = nil, resource: String = "weekly"
    ) -> UsageHistoryRecord {
        let resetsAt = resetsAt.map { utc($0) }
        let plain = resetsAt.map { PacePlanner.Window(resetsAt: $0, period: Fixture.week).plainValue(at: utc(at)) }
        return .point(.init(
            at: utc(at), cardID: "claude", resource: resource, used: used, limit: limit, resetsAt: resetsAt,
            windowSeconds: Fixture.week, pace: pace ?? plain, plain: plain
        ))
    }

    private func assertSegments(
        _ segments: [[PacePlanner.LinePoint]], _ expected: [[(time: String, value: Double)]],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(segments.map { $0.map(\.time) }, expected.map { $0.map { utc($0.time) } }, file: file, line: line)
        for (point, corner) in zip(segments.joined(), expected.joined()) {
            XCTAssertEqual(point.value, corner.value, accuracy: 0.001, "at \(corner.time)", file: file, line: line)
        }
    }
}
