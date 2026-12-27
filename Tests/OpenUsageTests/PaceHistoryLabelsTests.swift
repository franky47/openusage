import XCTest
@testable import OpenUsage

final class PaceHistoryLabelsTests: XCTestCase {
    func testAResetLabelStartsRightOfItsLineAndSlidesLeftOnlyToFit() {
        XCTAssertEqual(resetLabels(at: [10, 100, 380], widths: [20, 60, 60]), [13...33, 103...163, 340...400])
    }

    func testResetLabelsKeepAGapBetweenThem() {
        XCTAssertEqual(resetLabels(at: [100, 130], widths: [60, 60]), [70...130, 133...193])
        XCTAssertEqual(resetLabels(at: [330, 370], widths: [60, 60]), [277...337, 340...400])
    }

    func testResetLabelsNearTheLeftEdgeMoveRightToMakeRoom() {
        XCTAssertEqual(resetLabels(at: [10, 40], widths: [60, 60]), [0...60, 63...123])
    }

    func testAResetLabelWithoutRoomInThePlotGoesAway() {
        XCTAssertEqual(resetLabels(at: [10, 40], widths: [250, 250]), [13...263, nil])
    }

    func testALabelThatFitsExactlyStays() {
        let labels = PaceHistoryLabels.resets(at: [32, 32, 412], widths: [100.3, 100.3, 173.4], in: 32...412, gap: 3)

        XCTAssertEqual(labels.compactMap { $0 }.count, 3)
        XCTAssertEqual(resetLabels(at: [300, 390], widths: [64.1, 40.2]).compactMap { $0 }.count, 2)
    }

    func testALabelThatGoesAwayLeavesNoRoomTaken() {
        XCTAssertEqual(resetLabels(at: [100, 200], widths: [20, 500]), [103...123, nil])
    }

    func testTheQuotaLabelStartsRightOfItsWindowStart() {
        XCTAssertEqual(quotaLabel(after: 100, before: 220, avoiding: []), 103...143)
        XCTAssertEqual(quotaLabel(after: 100, before: 220, avoiding: [146...200]), 103...143)
    }

    func testTheQuotaLabelMovesRightOfResetLabelsAndNeverLeftOfItsWindowStart() {
        XCTAssertEqual(quotaLabel(after: 100, before: 220, avoiding: [110...130]), 133...173)
        XCTAssertEqual(quotaLabel(after: 100, before: 220, avoiding: [80...102, 145...170]), 173...213)
        XCTAssertNil(quotaLabel(after: 100, before: 220, avoiding: [110...190]))
    }

    func testTheQuotaLabelStaysBeforeTheNextWindowStart() {
        XCTAssertEqual(quotaLabel(after: 100, before: 143, avoiding: []), 103...143)
        XCTAssertNil(quotaLabel(after: 100, before: 142, avoiding: []))
    }

    func testResetLabelsStayRightOfTheUsedResetsWhenTheyFit() {
        XCTAssertEqual(resetLabels(at: [210, 220], widths: [90, 90], after: 205), [208...298, 301...391])
        XCTAssertEqual(resetLabels(at: [210], widths: [90], after: nil), [213...303])
    }

    func testResetLabelsUseTheWholePlotWhenTheyDoNotFitRightOfTheUsedResets() {
        XCTAssertEqual(resetLabels(at: [210, 220], widths: [110, 110], after: 205), [110...220, 223...333])
    }

    func testMarksThatDoNotTouchStayApart() {
        XCTAssertEqual(PaceHistoryLabels.touching([100, 109, 200], width: 8), [[100], [109], [200]])
        XCTAssertEqual(PaceHistoryLabels.touching([], width: 8), [])
    }

    func testMarksThatTouchShareAGroup() {
        XCTAssertEqual(PaceHistoryLabels.touching([100, 100.2, 200], width: 8), [[100, 100.2], [200]])
        XCTAssertEqual(PaceHistoryLabels.touching([112, 100, 106], width: 8), [[100, 106, 112]])
        XCTAssertEqual(PaceHistoryLabels.touching([100, 108], width: 8), [[100, 108]])
    }

    private func resetLabels(
        at lines: [CGFloat], widths: [CGFloat], after usedResets: CGFloat? = nil
    ) -> [ClosedRange<CGFloat>?] {
        PaceHistoryLabels.resets(at: lines, widths: widths, in: 0...400, after: usedResets, gap: 3)
    }

    private func quotaLabel(
        after start: CGFloat, before end: CGFloat, avoiding resets: [ClosedRange<CGFloat>]
    ) -> ClosedRange<CGFloat>? {
        PaceHistoryLabels.quota(after: start, before: end, width: 40, avoiding: resets, gap: 3)
    }
}
