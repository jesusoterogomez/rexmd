import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct BackdropFrameTests {
  private func input(backdrop: UInt32?, height: Int) -> FrameInput {
    FrameInput(
      slices: [Slice(tileIndex: 0, srcY: 0, height: 400, row: 3, offsetY: 56)], tileImage: { 1000 + UInt32($0) },
      previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 600, paneWidthPx: 1200, thumb: nil, thumbRow: 0,
      thumbOffsetY: 0, thumbX: 0, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30, barHeightPx: 76, progressHeightPx: 4,
      backdrop: backdrop, backdropRow: 3, backdropOffsetY: 16, backdropHeightPx: height)
  }

  /// While overscroll pulls the page down, the strip fills the gap from the page area's top, as wide as the pane.
  @Test func theStripIsPlacedFromThePageAreasTopForTheGapsHeight() {
    let (out, _) = encodeFrame(input(backdrop: 77, height: 40))
    #expect(out.contains(Kitty.place(
      id: 77, placement: 1, row: 3, srcX: 0, srcY: 0, srcW: 1200, srcH: 40, offsetX: 0, offsetY: 16, z: 0)))
  }

  @Test func noGapRemovesTheStripsPlacement() {
    let (out, _) = encodeFrame(input(backdrop: 77, height: 0))
    #expect(out.contains(Kitty.deletePlacement(id: 77, placement: 1)))
    #expect(!out.contains("i=77,p=1,x="))
  }

  @Test func aGapBelowThePageIsPlacedAsASecondPlacementOfTheSameImage() {
    var frame = input(backdrop: 77, height: 0)
    frame.backdropBottomRow = 9
    frame.backdropBottomOffsetY = 5
    frame.backdropBottomHeightPx = 300
    let (out, _) = encodeFrame(frame)
    #expect(out.contains(Kitty.place(
      id: 77, placement: 2, row: 9, srcX: 0, srcY: 0, srcW: 1200, srcH: 300, offsetX: 0, offsetY: 5, z: 0)))
    #expect(out.contains(Kitty.deletePlacement(id: 77, placement: 1)))
  }

  @Test func noGapBelowRemovesTheSecondPlacement() {
    let (out, _) = encodeFrame(input(backdrop: 77, height: 40))
    #expect(out.contains(Kitty.deletePlacement(id: 77, placement: 2)))
  }

  // A page area 1000 px tall.
  private func gaps(offset: Int, page: Int) -> BackdropGaps {
    backdropGaps(offsetPx: offset, viewHeightPx: 1000, pageHeightPx: page, maxTopPx: 901)
  }

  @Test func aShortPageIsFilledFromItsEndToTheAreasBottom() {
    #expect(gaps(offset: 0, page: 400) == BackdropGaps(topPx: 0, bottomStartPx: 400, bottomPx: 600))
  }

  @Test func aLongPageAtRestHasNoFill() {
    #expect(gaps(offset: 0, page: 5000) == BackdropGaps(topPx: 0, bottomStartPx: 1000, bottomPx: 0))
    #expect(gaps(offset: 4000, page: 5000) == BackdropGaps(topPx: 0, bottomStartPx: 1000, bottomPx: 0))
  }

  @Test func aLongPagePulledPastItsEndHasNoFill() {
    #expect(gaps(offset: 4300, page: 5000) == BackdropGaps(topPx: 0, bottomStartPx: 1000, bottomPx: 0))
  }

  @Test func aShortPagePulledDownFillsTheTopGapAndTheGapBelow() {
    #expect(gaps(offset: -200, page: 400) == BackdropGaps(topPx: 200, bottomStartPx: 600, bottomPx: 400))
  }

  @Test func aShortPagePulledUpKeepsTheGapBelowFilled() {
    #expect(gaps(offset: 150, page: 400) == BackdropGaps(topPx: 0, bottomStartPx: 250, bottomPx: 750))
    #expect(gaps(offset: 900, page: 400) == BackdropGaps(topPx: 0, bottomStartPx: 0, bottomPx: 1000))
  }

  @Test func theTopGapIsCapped() {
    #expect(gaps(offset: -5000, page: 400) == BackdropGaps(topPx: 901, bottomStartPx: 1000, bottomPx: 0))
  }

  @Test func withoutAStripImageNothingIsSaidAboutOne() {
    let (out, _) = encodeFrame(input(backdrop: nil, height: 0))
    #expect(!out.contains("i=77"))
  }
}
