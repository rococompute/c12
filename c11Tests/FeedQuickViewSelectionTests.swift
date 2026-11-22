import XCTest
#if canImport(c11_DEV)
@testable import c11_DEV
#elseif canImport(c11)
@testable import c11
#endif

final class FeedQuickViewSelectionTests: XCTestCase {
    private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

    func testOpeningFilterUsesNewestWaitingTimestampRegardlessOfOrder() {
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [50, 10], turns: [30, 60]), .turns)
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [10, 70, 50], turns: [60, 30]), .asks)
    }

    func testTurnsWithoutAsksOpenTurnsEvenWithMissingTimestamps() {
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [], turns: [20]), .turns)
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [], turns: [nil]), .turns)
    }

    func testEmptyAndAsksOnlyFeedsOpenAsks() {
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [], turns: []), .asks)
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [nil, 20], turns: []), .asks)
    }

    func testTiedOrEntirelyUnknownClocksPreferAsks() {
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [20], turns: [20]), .asks)
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [nil], turns: [nil]), .asks)
    }

    func testKnownClockWinsOverMissingClock() {
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [nil], turns: [20]), .turns)
        XCTAssertEqual(FeedQuickViewSelection.openingFilter(asks: [20], turns: [nil]), .asks)
    }

    func testInsertAndClockRefreshKeepIdentityRemovalChoosesOldIndexThenLast() {
        var selection = FeedQuickViewSelection()
        selection.update([id(1), id(2), id(3)])
        selection.move(1)
        XCTAssertEqual(selection.selectedPanelID, id(2))
        selection.update([id(4), id(1), id(2), id(3)])
        XCTAssertEqual(selection.selectedPanelID, id(2))
        selection.update([id(4), id(1), id(2), id(3)]) // Clock/display-only change.
        XCTAssertEqual(selection.selectedPanelID, id(2))
        selection.update([id(4), id(1), id(3)])
        XCTAssertEqual(selection.selectedPanelID, id(3))
        selection.update([id(4), id(1)])
        XCTAssertEqual(selection.selectedPanelID, id(1))
        selection.update([])
        XCTAssertNil(selection.selectedPanelID)
    }

    func testFilterKeepsSharedIdentityOtherwiseFirstAndArrowsClamp() {
        var selection = FeedQuickViewSelection()
        selection.update([id(1), id(2)])
        selection.select(id(2))
        selection.switchFilter(.turns, panelIDs: [id(3), id(2)])
        XCTAssertEqual(selection.selectedPanelID, id(2))
        selection.switchFilter(.asks, panelIDs: [id(4), id(1)])
        XCTAssertEqual(selection.selectedPanelID, id(4))
        selection.move(-100)
        XCTAssertEqual(selection.selectedPanelID, id(4))
        selection.move(100)
        XCTAssertEqual(selection.selectedPanelID, id(1))
        selection.select(id(9))
        XCTAssertEqual(selection.selectedPanelID, id(1))
    }
}
