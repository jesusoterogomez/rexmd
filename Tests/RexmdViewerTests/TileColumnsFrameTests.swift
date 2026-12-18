import RexmdTerminal
import RexmdViewer
import Testing

/// A pane much wider than the page's content column gets tiles of only the columns anything is drawn in
/// (`Page.drawnColumns`), and the backdrop fills the margins beside them.
@Suite struct TileColumnsFrameTests {
  // A pane 4560 px wide, cells 16 x 30, the page area from row 3, 16 px down, 2624 px tall; tiles of columns 1464..<3096.
  private func input(backdrop: UInt32? = 77, gap: Int = 0) -> FrameInput {
    FrameInput(
      slices: [Slice(tileIndex: 0, srcY: 0, height: 400, row: 3, offsetY: 16)], tileImage: { 1000 + UInt32($0) },
      previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 600, paneWidthPx: 4560, thumb: nil, thumbRow: 0,
      thumbOffsetY: 0, thumbX: 0, lastRow: 90, cellWidthPx: 16, cellHeightPx: 30, barHeightPx: 76, progressHeightPx: 4,
      tileX: 1464, tileWidthPx: 1632, pageAreaHeightPx: 2624, backdrop: backdrop, backdropRow: 3, backdropOffsetY: 16,
      backdropHeightPx: gap)
  }

  @Test func tilesArePlacedAtTheirColumns() {
    let (out, _) = encodeFrame(input())
    // 1464 px is column 92 (1-based), 8 px in.
    #expect(out.contains(Kitty.place(
      id: 1000, placement: 1, row: 3, column: 92, srcX: 0, srcY: 0, srcW: 1632, srcH: 400, offsetX: 8, offsetY: 16,
      z: 0)))
  }

  @Test func theBackdropFillsTheMarginsDownThePageArea() {
    let (out, _) = encodeFrame(input())
    #expect(out.contains(Kitty.place(
      id: 77, placement: 3, row: 3, srcX: 0, srcY: 0, srcW: 1464, srcH: 2624, offsetX: 0, offsetY: 16, z: 0)))
    // The right margin starts at 3096 px: column 194, 8 px in, and runs to the pane's edge.
    #expect(out.contains(Kitty.place(
      id: 77, placement: 4, row: 3, column: 194, srcX: 0, srcY: 0, srcW: 1464, srcH: 2624, offsetX: 8, offsetY: 16,
      z: 0)))
  }

  @Test func aGapIsFilledAcrossTheTilesColumnsOnly() {
    let (out, _) = encodeFrame(input(gap: 40))
    #expect(out.contains(Kitty.place(
      id: 77, placement: 1, row: 3, column: 92, srcX: 0, srcY: 0, srcW: 1632, srcH: 40, offsetX: 8, offsetY: 16, z: 0)))
  }

  @Test func tilesAsWideAsThePaneHaveNoMargins() {
    var frame = input()
    frame.tileX = 0
    frame.tileWidthPx = 4560
    let (out, _) = encodeFrame(frame)
    #expect(out.contains(Kitty.place(
      id: 1000, placement: 1, row: 3, srcX: 0, srcY: 0, srcW: 4560, srcH: 400, offsetX: 0, offsetY: 16, z: 0)))
    #expect(out.contains(Kitty.deletePlacement(id: 77, placement: 3)))
    #expect(out.contains(Kitty.deletePlacement(id: 77, placement: 4)))
  }

  @Test func theBackdropIsAsWideAsTheWidestPartItFills() {
    #expect(backdropWidthPx(paneWidthPx: 4560, tileColumns: 1464..<3096) == 1632)
    #expect(backdropWidthPx(paneWidthPx: 9000, tileColumns: 3684..<5316) == 3684)
    #expect(backdropWidthPx(paneWidthPx: 1200, tileColumns: 0..<1200) == 1200)
  }
}
