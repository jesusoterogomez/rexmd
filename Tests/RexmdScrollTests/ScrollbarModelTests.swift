import RexmdScroll
import Testing

/// A scrollbar at scale 2 in a pane 1200 px wide, with a 1000 px track starting below a 30 px bar.
func scrollbar() -> ScrollbarModel {
  var s = ScrollbarModel(scale: 2)
  s.trackHeightPx = 1000
  s.trackTopPx = 30
  s.paneWidthPx = 1200
  return s
}

@Suite struct ScrollbarModelTests {
  // MARK: the brief's tests

  @Test func thumbGeometry() {
    var s = ScrollbarModel(scale: 2); s.trackHeightPx = 1000; s.trackTopPx = 30; s.paneWidthPx = 1200
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 4000) == 250)
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 400_000) == 64)
    #expect(s.thumbTopPx(offset: 0, maxOffset: 3000, thumbLength: 250) == 30)
    #expect(s.thumbTopPx(offset: 3000, maxOffset: 3000, thumbLength: 250) == 780)
    #expect(s.offset(forThumbTop: 405, maxOffset: 3000, thumbLength: 250) == 1500)
  }

  @Test func fadeTimeline() {
    var s = ScrollbarModel(scale: 2); s.paneWidthPx = 1200
    #expect(s.opacityStep(at: 0) == 0)
    s.noteScroll(at: 10)
    #expect(s.opacityStep(at: 11.1) == 3)
    #expect(s.opacityStep(at: 11.25) == 2)
    #expect(s.opacityStep(at: 11.33) == 1)
    #expect(s.opacityStep(at: 11.5) == 0)
    s.pointerMoved(x: 1190, y: 500, at: 20)
    #expect(s.opacityStep(at: 20.5) == 3)
  }

  // MARK: geometry edge cases

  /// A page no taller than the view has nothing to scroll, so it has no thumb: length 0, at the top of the track.
  @Test func pageThatFitsHasNoThumb() {
    let s = scrollbar()
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 1000) == 0)
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 400) == 0)
    #expect(s.thumbTopPx(offset: 0, maxOffset: 0, thumbLength: 0) == 30)
    #expect(s.offset(forThumbTop: 500, maxOffset: 0, thumbLength: 0) == 0)
    #expect(!s.isOverThumb(x: 1180, y: 30, thumbTop: 30, thumbLength: 0))
  }

  /// The 32 pt minimum never makes the thumb longer than its track; a thumb as long as the track does not move and
  /// dragging it scrolls nowhere.
  @Test func thumbNeverOutgrowsTheTrack() {
    var s = scrollbar()
    s.trackHeightPx = 40
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 400_000) == 40)
    #expect(s.thumbTopPx(offset: 3000, maxOffset: 3000, thumbLength: 40) == 30)
    #expect(s.offset(forThumbTop: 60, maxOffset: 3000, thumbLength: 40) == 0)
    s.trackHeightPx = 0
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: 4000) == 0)
  }

  /// Offsets and thumb positions outside their range are held to it, and sizes that are not finite give no thumb.
  @Test func outOfRangeAndNonFiniteInputs() {
    let s = scrollbar()
    #expect(s.thumbTopPx(offset: -500, maxOffset: 3000, thumbLength: 250) == 30)
    #expect(s.thumbTopPx(offset: 9000, maxOffset: 3000, thumbLength: 250) == 780)
    #expect(s.thumbTopPx(offset: .nan, maxOffset: 3000, thumbLength: 250) == 30)
    #expect(s.offset(forThumbTop: 0, maxOffset: 3000, thumbLength: 250) == 0)
    #expect(s.offset(forThumbTop: 2000, maxOffset: 3000, thumbLength: 250) == 3000)
    #expect(s.thumbLengthPx(viewHeight: .nan, pageHeight: 4000) == 0)
    #expect(s.thumbLengthPx(viewHeight: 1000, pageHeight: .infinity) == 0)
  }

  /// The thumb is 8 pt wide and 3 pt from the right edge; it can be grabbed anywhere within 16 pt of that edge along
  /// its length.
  @Test func thumbPlacementAndHitTesting() {
    let s = scrollbar()
    #expect(s.thumbWidthPx == 16)
    #expect(s.thumbLeftPx == 1200 - 6 - 16)
    #expect(s.isOverThumb(x: 1185, y: 100, thumbTop: 100, thumbLength: 250))
    #expect(s.isOverThumb(x: 1168, y: 349, thumbTop: 100, thumbLength: 250))
    #expect(!s.isOverThumb(x: 1167, y: 200, thumbTop: 100, thumbLength: 250))
    #expect(!s.isOverThumb(x: 1185, y: 350, thumbTop: 100, thumbLength: 250))
    #expect(!s.isOverThumb(x: 1185, y: 99, thumbTop: 100, thumbLength: 250))
  }

  // MARK: showing and fading

  /// Only a pointer within 16 pt of the right edge and below the bar shows the scrollbar, so reaching for the
  /// toggle at the top right does not.
  @Test func pointerShowsTheScrollbarOnlyNearTheRightEdgeBelowTheBar() {
    var s = scrollbar()
    s.pointerMoved(x: 1167, y: 500, at: 1)
    #expect(s.opacityStep(at: 1) == 0)
    s.pointerMoved(x: 1190, y: 10, at: 2)
    #expect(s.opacityStep(at: 2) == 0)
    s.pointerMoved(x: 1168, y: 500, at: 3)
    #expect(s.opacityStep(at: 3) == 3)
  }

  /// The latest scroll or nearby pointer restarts the 1.2 s; an earlier time passed afterwards does not shorten it.
  @Test func latestShowingEventWins() {
    var s = scrollbar()
    s.noteScroll(at: 10)
    s.noteScroll(at: 11)
    #expect(s.opacityStep(at: 12.1) == 3)
    s.noteScroll(at: 5)
    #expect(s.opacityStep(at: 12.1) == 3)
    #expect(s.opacityStep(at: 12.4) == 0)
    s.noteScroll(at: .nan)
    #expect(s.opacityStep(at: 12.4) == 0)
  }
}
