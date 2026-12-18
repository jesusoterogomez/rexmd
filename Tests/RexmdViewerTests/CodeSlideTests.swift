import CoreGraphics
@testable import RexmdViewer
import Testing

/// Which part of a wide code block its sliding picture holds.
@Suite struct CodeSlideTests {
  @Test func aPictureHoldsTheWholeCodeWhenItFits() {
    #expect(codeSlideColumns(offsetPx: 300, shownWidthPx: 1_000, totalWidthPx: 2_600, maxWidthPx: 8_192) == 0..<2_600)
    #expect(codeSlideColumns(offsetPx: 0, shownWidthPx: 1_000, totalWidthPx: 8_192, maxWidthPx: 8_192) == 0..<8_192)
  }

  @Test func aPictureOfVeryLongLinesHoldsAWindowAroundWhatShows() {
    // Centred on the columns shown at the offset: 3,000 on each side of 10,000..<11,000.
    #expect(
      codeSlideColumns(offsetPx: 10_000, shownWidthPx: 1_000, totalWidthPx: 40_000, maxWidthPx: 7_000)
        == 7_000..<14_000)
    // Held inside the code at either end.
    #expect(codeSlideColumns(offsetPx: 500, shownWidthPx: 1_000, totalWidthPx: 40_000, maxWidthPx: 7_000) == 0..<7_000)
    #expect(
      codeSlideColumns(offsetPx: 39_000, shownWidthPx: 1_000, totalWidthPx: 40_000, maxWidthPx: 7_000)
        == 33_000..<40_000)
  }

  @Test func noPictureWhenNotEvenWhatShowsFits() {
    #expect(codeSlideColumns(offsetPx: 0, shownWidthPx: 9_000, totalWidthPx: 20_000, maxWidthPx: 8_192) == nil)
    #expect(codeSlideColumns(offsetPx: 0, shownWidthPx: 0, totalWidthPx: 20_000, maxWidthPx: 8_192) == nil)
  }

  @Test func aPictureHoldsTheBlocksRowsNearTheView() {
    // The view shows page rows 1,000..<2,000; 200 rows either side are kept for a small vertical move.
    #expect(codeSlideRows(box: 400..<5_000, viewTopPx: 1_000, viewHeightPx: 1_000, marginPx: 200) == 800..<2_200)
    #expect(codeSlideRows(box: 1_100..<1_300, viewTopPx: 1_000, viewHeightPx: 1_000, marginPx: 200) == 1_100..<1_300)
    #expect(codeSlideRows(box: 1_900..<2_500, viewTopPx: 1_000, viewHeightPx: 1_000, marginPx: 200) == 1_900..<2_200)
    // A block wholly out of the view has none to hold.
    #expect(codeSlideRows(box: 2_100..<2_500, viewTopPx: 1_000, viewHeightPx: 1_000, marginPx: 200) == nil)
  }

  @Test func theWidestPictureLeavesRoomForItsRows() {
    #expect(maxCodeSlideWidthPx(rows: 200) == 8_192)
    #expect(maxCodeSlideWidthPx(rows: 4_000) == 4_000)
    #expect(maxCodeSlideWidthPx(rows: 0) == 8_192)
  }

  @Test func aSlideShowsWhileItsPictureCoversWhatTheBlockShows() {
    // The picture shows at page rows 800..<2,200; the view is 1,000 rows tall.
    func covers(sourceX: Int, pictureWidthPx: Int = 7_000, box: Range<Int> = 400..<5_000, viewTopPx: Int) -> Bool {
      slideCovers(
        rect: CGRect(x: 80, y: 800, width: 1_000, height: 1_400), sourceX: sourceX, pictureWidthPx: pictureWidthPx,
        box: box, viewTopPx: viewTopPx, viewHeightPx: 1_000)
    }
    #expect(covers(sourceX: 0, pictureWidthPx: 1_000, viewTopPx: 1_000))
    #expect(covers(sourceX: 6_000, viewTopPx: 900))
    // Past the picture's columns on either side.
    #expect(!covers(sourceX: -1, viewTopPx: 1_000))
    #expect(!covers(sourceX: 6_001, viewTopPx: 1_000))
    // The view moved to rows of the block the picture does not hold.
    #expect(!covers(sourceX: 0, viewTopPx: 700))
    #expect(!covers(sourceX: 0, viewTopPx: 1_300))
    // Rows past the block's end need no picture.
    #expect(covers(sourceX: 0, box: 400..<2_200, viewTopPx: 1_300))
  }
}
