import CoreGraphics
import RexmdTerminal
@testable import RexmdViewer
import Testing

@Suite struct DiagramSlideTests {
  /// A view 1,000 px tall under a 60 px bar.
  private func place(_ rect: CGRect, sourceX: Int = 0, pageOffset: Int) -> FrameImage? {
    pagePlacement(id: 7, rect: rect, sourceX: sourceX, pageOffsetPx: pageOffset, viewTopPx: 60, viewHeightPx: 1_000)
  }

  @Test func aSlideShowsAcrossItsBoxFromTheOffsetWhereThePageHasIt() {
    let box = CGRect(x: 56, y: 400, width: 1_088, height: 200)
    #expect(
      place(box, sourceX: 517, pageOffset: 100)
        == FrameImage(id: 7, sourceX: 517, sourceY: 0, widthPx: 1_088, heightPx: 200, x: 56, y: 360))
  }

  @Test func aSlideIsCutToTheViewAboveAndBelow() {
    let box = CGRect(x: 56, y: 400, width: 1_088, height: 200)
    // Its top 50 rows are above the view (under the bar).
    #expect(
      place(box, sourceX: 3, pageOffset: 450)
        == FrameImage(id: 7, sourceX: 3, sourceY: 50, widthPx: 1_088, heightPx: 150, x: 56, y: 60))
    // Its bottom 120 rows are below the view.
    #expect(
      place(box, pageOffset: -520)
        == FrameImage(id: 7, sourceX: 0, sourceY: 0, widthPx: 1_088, heightPx: 80, x: 56, y: 980))
    // Wholly out of the view: not placed.
    #expect(place(box, pageOffset: 600) == nil)
    #expect(place(box, pageOffset: -1_000) == nil)
  }
}
