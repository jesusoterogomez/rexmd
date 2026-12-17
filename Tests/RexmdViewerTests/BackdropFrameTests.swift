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

  @Test func withoutAStripImageNothingIsSaidAboutOne() {
    let (out, _) = encodeFrame(input(backdrop: nil, height: 0))
    #expect(!out.contains("i=77"))
  }
}
