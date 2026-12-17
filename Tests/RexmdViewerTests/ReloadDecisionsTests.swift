import CoreGraphics
import RexmdTerminal
import RexmdViewer
import Testing

@Suite struct ReloadDecisionsTests {
  /// The new page replaces the shown one only once the reader's place and a view below it are laid out, so the swap
  /// lands on the exact place with every visible tile drawable.
  @Test func newPagesSwapInOnceLaidOutThroughThePlace() {
    func swaps(laidOut: CGFloat, complete: Bool = false, animating: Bool = false) -> Bool {
      canSwapIn(
        placeEndY: 50_000, viewHeightPx: 1_000, laidOutHeightPx: laidOut, isLayoutComplete: complete,
        isAnimating: animating)
    }
    #expect(!swaps(laidOut: 50_999))
    #expect(swaps(laidOut: 51_000))
    // Near the end the view reaches past the page: only a complete layout is exact there.
    #expect(swaps(laidOut: 50_500, complete: true))
    // A spring moving the view (as after `g`) is let finish first.
    #expect(!swaps(laidOut: 51_000, animating: true))
  }

  /// A file read half-written shows a short page, clamping the view to its end; the full text read next goes back to
  /// the reader's line. Once the reader scrolls, their new place is read from the view.
  @Test func theWantedPlaceSurvivesAShortVersionAndGivesWayToScrolling() {
    let line400 = SourceAnchor(line: 400, fraction: 0.25)
    let endOfShortPage = SourceAnchor(line: 200, fraction: 0)
    let line90 = SourceAnchor(line: 90, fraction: 0.5)
    var place = ReaderPlace()
    // First change: nothing wanted yet, so the view says where the reader is.
    #expect(place.current { line400 } == line400)
    place.placed(line400, pending: false)   // the short version swapped in; the view shows its end
    // Second change (the full text): the wanted line, not the clamped view.
    #expect(place.current { endOfShortPage } == line400)
    place.placed(line400, pending: false)
    place.forget()                          // the reader scrolls
    #expect(place.current { line90 } == line90)
  }

  @Test func aPlaceShownByEstimateIsPendingUntilSettled() {
    var place = ReaderPlace()
    place.placed(SourceAnchor(line: 9_000, fraction: 0), pending: true)
    #expect(place.isPending)
    place.settled()
    #expect(!place.isPending && place.wanted == SourceAnchor(line: 9_000, fraction: 0))
  }

  /// Changes faster than a replacement wait for it, the latest winning, so each replacement that completes is shown.
  @Test func changesDuringAReplacementWaitAndTheLatestWins() {
    var queue = ReplacementQueue<Int>()
    #expect(queue.submit(1, whileReplacing: false) == 1)   // starts at once
    #expect(queue.submit(2, whileReplacing: true) == nil)
    #expect(queue.submit(3, whileReplacing: true) == nil)
    #expect(queue.held == 3)
    #expect(queue.takeHeld() == 3)                         // 1 shown: 3 starts, 2 never does
    #expect(queue.takeHeld() == nil)
  }

  @Test func fileNotFoundIsCentredBelowTheBarInTheGivenColour() {
    let geometry = ViewerGeometry(pane: PaneSize(columns: 80, rows: 41, widthPx: 1280, heightPx: 1312), scale: 2)
    let notice = fileNotFoundNotice(geometry: geometry, color: RGB(r: 1, g: 2, b: 3))
    // The 54 px bar reaches into row 2 of these 32 px rows, so rows 3 to 41 hold the page's text; "File not found" is
    // 14 columns.
    #expect(notice == "\u{1b}[22;34H\u{1b}[38;2;1;2;3mFile not found\u{1b}[39m")
    let narrow = ViewerGeometry(pane: PaneSize(columns: 8, rows: 4, widthPx: 128, heightPx: 128), scale: 2)
    #expect(fileNotFoundNotice(geometry: narrow, color: RGB(r: 1, g: 2, b: 3)).contains("[3;1H\u{1b}[38;2;1;2;3mFile not\u{1b}"))
  }
}
