import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ViewerFrameTests {
  // MARK: the brief's test

  @Test func frameIsOneSynchronizedUpdateAndDropsStalePlacements() {
    let input = FrameInput(slices: [Slice(tileIndex: 3, srcY: 10, height: 502, row: 2, offsetY: 0)], tileImage: { _ in 1003 },
      previouslyPlaced: [1002, 1003], bar: 1, progress: 2, progressWidthPx: 600, paneWidthPx: 1200,
      thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59)
    let (out, placed) = encodeFrame(input)
    #expect(out.hasPrefix(Kitty.beginSync) && out.hasSuffix(Kitty.endSync))
    #expect(out.contains(Kitty.deletePlacement(id: 1002, placement: 1)))
    #expect(!out.contains(Kitty.deletePlacement(id: 1003, placement: 1)))
    #expect(out.contains("i=2,p=1,x=0,y=0,w=600"))
    #expect(placed == [1003])
  }

  // MARK: more

  private func input(
    slices: [Slice] = [], progressWidthPx: Int = 600, thumb: UInt32? = nil, thumbRow: Int = 0, thumbOffsetY: Int = 0,
    thumbX: Int = 0
  ) -> FrameInput {
    FrameInput(
      slices: slices, tileImage: { 1000 + UInt32($0) }, previouslyPlaced: [], bar: 1, progress: 2,
      progressWidthPx: progressWidthPx, paneWidthPx: 1200, thumb: thumb, thumbRow: thumbRow,
      thumbOffsetY: thumbOffsetY, thumbX: thumbX, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30, progressHeightPx: 4,
      thumbWidthPx: 16, thumbLengthPx: 200)
  }

  @Test func tilesAreCroppedPlacedUnderTheChrome() {
    let (out, placed) = encodeFrame(input(slices: [
      Slice(tileIndex: 0, srcY: 100, height: 412, row: 2, offsetY: 0),
      Slice(tileIndex: 1, srcY: 0, height: 300, row: 15, offsetY: 22),
    ]))
    #expect(out.contains(Kitty.place(
      id: 1000, placement: 1, row: 2, srcX: 0, srcY: 100, srcW: 1200, srcH: 412, offsetX: 0, offsetY: 0, z: 0)))
    #expect(out.contains(Kitty.place(
      id: 1001, placement: 1, row: 15, srcX: 0, srcY: 0, srcW: 1200, srcH: 300, offsetX: 0, offsetY: 22, z: 0)))
    #expect(placed == [1000, 1001])
  }

  @Test func barAndProgressSitOnTheFirstRowAboveTheTiles() {
    let (out, _) = encodeFrame(input(progressWidthPx: 321))
    #expect(out.contains(Kitty.place(
      id: 1, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: 1200, srcH: 30, offsetX: 0, offsetY: 0, z: 1)))
    // The strip covers the bar's bottom 4 px: 26 px down a 30 px cell.
    #expect(out.contains(Kitty.place(
      id: 2, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: 321, srcH: 4, offsetX: 0, offsetY: 26, z: 2)))
  }

  @Test func noProgressDeletesTheStripRatherThanPlacingItWhole() {
    // `w=0` would mean the whole image to the terminal.
    let (out, _) = encodeFrame(input(progressWidthPx: 0))
    #expect(out.contains(Kitty.deletePlacement(id: 2, placement: 1)))
    #expect(!out.contains("i=2,p=1,x=0"))
  }

  @Test func thumbIsPlacedAtItsColumnAndPixelOffset() {
    // x 1174 is column 74 (1-based), 6 px into it.
    let (out, _) = encodeFrame(input(thumb: 9, thumbRow: 3, thumbOffsetY: 12, thumbX: 1174))
    #expect(out.contains(Kitty.place(
      id: 9, placement: 1, row: 3, column: 74, srcX: 0, srcY: 0, srcW: 16, srcH: 200, offsetX: 6, offsetY: 12, z: 2)))
  }

  @Test func noThumbPlacesNone() {
    let (out, _) = encodeFrame(input(thumb: nil))
    #expect(out.components(separatedBy: "a=p,").count == 3)  // bar and progress only
  }

  @Test func tooSmallShowsMessage() {
    let screen = tooSmallScreen(columns: 10)
    #expect(screen.hasPrefix(Kitty.beginSync) && screen.hasSuffix(Kitty.endSync))
    #expect(screen.contains(Kitty.deleteAllPlacements()))
    #expect(screen.contains("\u{1b}[1;1Hrexmd: pan"))
    #expect(!screen.contains("rexmd: pane"))
    #expect(tooSmallScreen(columns: 80).contains("rexmd: pane too small"))
  }

  @Test func paneGeometry() {
    let g = ViewerGeometry(pane: PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770))
    #expect(g.cellHeightPx == 30 && g.cellWidthPx == 16)
    #expect(g.viewHeightPx == 58 * 30)
    #expect(g.firstPageRow == 2)
    #expect(!g.isTooSmall)
    #expect(ViewerGeometry(pane: PaneSize(columns: 75, rows: 3, widthPx: 1200, heightPx: 90)).isTooSmall)
    #expect(!ViewerGeometry(pane: PaneSize(columns: 75, rows: 4, widthPx: 1200, heightPx: 120)).isTooSmall)
    #expect(ViewerGeometry(pane: PaneSize(columns: 7, rows: 59, widthPx: 119, heightPx: 1770)).isTooSmall)
    #expect(!ViewerGeometry(pane: PaneSize(columns: 7, rows: 59, widthPx: 120, heightPx: 1770)).isTooSmall)
  }
}
