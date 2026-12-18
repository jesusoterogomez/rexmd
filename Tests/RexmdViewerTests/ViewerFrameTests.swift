import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ViewerFrameTests {
  // MARK: the brief's test

  @Test func frameIsOneSynchronizedUpdateAndDropsStalePlacements() {
    let input = FrameInput(slices: [Slice(tileIndex: 3, srcY: 10, height: 502, row: 2, offsetY: 0)], tileImage: { _ in 1003 },
      previouslyPlaced: [1002, 1003], bar: 1, progress: 2, progressWidthPx: 600, paneWidthPx: 1200,
      thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59, barHeightPx: 54)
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
      thumbOffsetY: thumbOffsetY, thumbX: thumbX, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30, barHeightPx: 54,
      progressHeightPx: 4, thumbWidthPx: 16, thumbLengthPx: 200)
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

  @Test func barAndProgressSitAtTheTopAboveTheTiles() {
    let (out, _) = encodeFrame(input(progressWidthPx: 321))
    // The 54 px bar starts on row 1 and reaches into row 2.
    #expect(out.contains(Kitty.place(
      id: 1, placement: 1, row: 1, srcX: 0, srcY: 0, srcW: 1200, srcH: 54, offsetX: 0, offsetY: 0, z: 1)))
    // The strip covers the bar's bottom 4 px, pixels 50 ..< 54: placed from row 2, 20 px down its 30 px cell, as a
    // placement offset must stay inside its cell.
    #expect(out.contains(Kitty.place(
      id: 2, placement: 1, row: 2, srcX: 0, srcY: 0, srcW: 321, srcH: 4, offsetX: 0, offsetY: 20, z: 2)))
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

  /// The bar is 38 pt: 76 px at scale 2 over 30 px cells, so the page starts 16 px down row 3, and cell text in the
  /// page area starts on row 4, the first row wholly below the bar.
  @Test func paneGeometry() {
    let g = ViewerGeometry(pane: PaneSize(columns: 75, rows: 59, widthPx: 1200, heightPx: 1770), scale: 2)
    #expect(g.cellHeightPx == 30 && g.cellWidthPx == 16)
    #expect(g.barHeightPx == 76 && g.viewTopPx == 76)
    #expect(g.pageTop.row == 3 && g.pageTop.offsetPx == 16)
    #expect(g.viewHeightPx == 59 * 30 - 76)
    #expect(g.firstPageRow == 4)
    #expect(!g.isTooSmall)
    // At scale 1 with 15 px cells: 38 px, 8 px down row 3.
    let small = ViewerGeometry(pane: PaneSize(columns: 75, rows: 59, widthPx: 600, heightPx: 885), scale: 1)
    #expect(small.barHeightPx == 38 && small.pageTop.row == 3 && small.pageTop.offsetPx == 8)
    // Cells taller than the bar: the bar is one cell, and the page starts on row 2.
    let tall = ViewerGeometry(pane: PaneSize(columns: 75, rows: 20, widthPx: 1200, heightPx: 1800), scale: 2)
    #expect(tall.barHeightPx == 90 && tall.pageTop.row == 2 && tall.pageTop.offsetPx == 0 && tall.firstPageRow == 2)
  }

  /// A pane needs two rows of page under the bar: at scale 2 with 30 px rows, 4 rows are too few under the 76 px bar
  /// and 5 are enough.
  @Test func tooSmallPanes() {
    #expect(ViewerGeometry(pane: PaneSize(columns: 75, rows: 3, widthPx: 1200, heightPx: 90), scale: 2).isTooSmall)
    #expect(ViewerGeometry(pane: PaneSize(columns: 75, rows: 4, widthPx: 1200, heightPx: 120), scale: 2).isTooSmall)
    let fiveRows = ViewerGeometry(pane: PaneSize(columns: 75, rows: 5, widthPx: 1200, heightPx: 150), scale: 2)
    #expect(!fiveRows.isTooSmall && fiveRows.viewHeightPx == 74)
    #expect(!ViewerGeometry(pane: PaneSize(columns: 75, rows: 5, widthPx: 600, heightPx: 75), scale: 1).isTooSmall)
    #expect(ViewerGeometry(pane: PaneSize(columns: 7, rows: 59, widthPx: 119, heightPx: 1770), scale: 2).isTooSmall)
    #expect(!ViewerGeometry(pane: PaneSize(columns: 7, rows: 59, widthPx: 120, heightPx: 1770), scale: 2).isTooSmall)
  }

  /// Under a bar that ends part-way down a row, slices start that far down the row, and stay contiguous.
  @Test func pageStartsRightUnderTheBar() {
    let slices = planFrame(
      offsetPx: 0, viewHeightPx: 900, pageHeightPx: 5000, tileHeightPx: 512, cellHeightPx: 30, firstRow: 2,
      firstRowOffsetPx: 24)
    #expect(slices.first == Slice(tileIndex: 0, srcY: 0, height: 512, row: 2, offsetY: 24))
    // Page row 512 is 536 px below row 2's top: row 2 + 17, 26 px down.
    #expect(slices.dropFirst().first == Slice(tileIndex: 1, srcY: 0, height: 388, row: 19, offsetY: 26))
  }}

@Suite struct LinkFooterFrameTests {
  private func input(footer: UInt32?) -> FrameInput {
    FrameInput(
      slices: [], tileImage: { _ in 0 }, previouslyPlaced: [], bar: 1, progress: 2, progressWidthPx: 0, paneWidthPx: 1200,
      thumb: nil, thumbRow: 0, thumbOffsetY: 0, thumbX: 0, lastRow: 59, cellWidthPx: 16, cellHeightPx: 30, barHeightPx: 54,
      progressHeightPx: 4, footer: footer, footerWidthPx: 300, footerHeightPx: 40, footerX: 40, footerY: 1000)
  }

  @Test func theFooterIsPlacedAtItsSpotAboveThePageAndNotPlacedWithoutAnImage() {
    let (out, _) = encodeFrame(input(footer: 9))
    // x 40 is column 3, 8 px in; y 1000 is row 34, 10 px down. Above a sliding diagram (z 1).
    #expect(out.contains(Kitty.place(
      id: 9, placement: 3, row: 34, column: 3, srcX: 0, srcY: 0, srcW: 300, srcH: 40, offsetX: 8, offsetY: 10, z: 2)))
    #expect(!encodeFrame(input(footer: nil)).output.contains("p=3"))
  }

  @Test func aSlidingDiagramGoesOverTheTilesAndItsIndicatorOverIt() {
    var frame = input(footer: nil)
    frame.diagramSlide = FrameImage(id: 20, sourceX: 517, sourceY: 0, widthPx: 1_088, heightPx: 200, x: 56, y: 360)
    frame.diagramSlideThumb = FrameImage(id: 21, widthPx: 300, heightPx: 6, x: 200, y: 551)
    let (out, placed) = encodeFrame(frame)
    // x 56 is column 4, 8 px in; y 360 is row 13, 0 px down; y 551 is row 19, 11 px down.
    #expect(out.contains(Kitty.place(
      id: 20, placement: 1, row: 13, column: 4, srcX: 517, srcY: 0, srcW: 1_088, srcH: 200, offsetX: 8, offsetY: 0, z: 1)))
    #expect(out.contains(Kitty.place(
      id: 21, placement: 1, row: 19, column: 13, srcX: 0, srcY: 0, srcW: 300, srcH: 6, offsetX: 8, offsetY: 11, z: 2)))
    // Not tiles: never deleted as a tile placement no longer shown.
    #expect(!placed.contains(20) && !placed.contains(21))
  }
}
