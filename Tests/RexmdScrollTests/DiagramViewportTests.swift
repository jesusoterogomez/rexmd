import CoreGraphics
import RexmdScroll
import Testing

@Suite struct DiagramViewportTests {
  /// A 4,000 x 600 px picture (a wide flowchart at scale 2) in a 1,600 x 1,000 px view, at scale 2: the margin is 48 px.
  private func wide(width: Double = 4_000, height: Double = 600) -> DiagramViewport {
    DiagramViewport(
      baseWidthPx: width, baseHeightPx: height, viewWidthPx: 1_600, viewHeightPx: 1_000, rowHeightPx: 36,
      columnStepPx: 54, scale: 2)
  }

  // MARK: Opening

  @Test func aPictureWiderThanTheViewOpensAt100PercentAtItsTopLeftAndOneNarrowerIsCentred() {
    let viewport = wide()
    #expect(viewport.zoom == 1)
    #expect(viewport.imageSize == (4_000, 600))
    // Too wide for the view: the margin in from the left. Its canvas fits the height: centred down.
    #expect(viewport.origin == (48, 200))
    let small = DiagramViewport(
      baseWidthPx: 400, baseHeightPx: 200, viewWidthPx: 1_600, viewHeightPx: 1_000, rowHeightPx: 36, columnStepPx: 54,
      scale: 2)
    #expect(small.origin == (600, 400))
  }

  @Test func aPictureTooLargeForTheTerminalOpensAtTheLargestZoomAllowed() {
    // 20,000 px wide at 100 %: no side may pass 10,000 px.
    let viewport = wide(width: 20_000, height: 400)
    #expect(viewport.zoom == 0.5 && viewport.maximumZoom == 0.5 && viewport.imageSize.widthPx == 10_000)
    // And no picture may hold more than 16 million pixels.
    let big = wide(width: 5_000, height: 5_000)
    #expect(big.maximumZoom == 0.8 && big.zoom == 0.8)
  }

  // MARK: Panning

  @Test func aDragMovesThePictureWithThePointerHeldToItsCanvas() {
    var viewport = wide()
    viewport.beginDrag()
    viewport.drag(byX: -500, y: 0)
    #expect(viewport.origin.x == 48 - 500 && viewport.isDragging)
    // Past the right end: the picture's right edge stops the margin in from the view's right edge.
    viewport.drag(byX: -100_000, y: 0)
    #expect(viewport.origin.x + 4_000 == 1_600 - 48)
    // Past the left end: its left edge stops the margin in.
    viewport.drag(byX: 100_000, y: 0)
    #expect(viewport.origin.x == 48)
    // Its canvas fits the height: it stays centred.
    viewport.drag(byX: 0, y: 300)
    #expect(viewport.origin.y == 200)
    viewport.endDrag()
    #expect(!viewport.isDragging)
  }

  @Test func aClaimedTrackpadGesturePansBothAxesOneToOneAndRubberBandsAtTheEdge() {
    var viewport = wide(height: 3_000)
    // Unclaimed: the gesture may be over another pane, so nothing moves.
    viewport.nativeScroll(deltaXPx: 100, deltaYPx: 50, phase: .began, momentum: .none, at: 0)
    #expect(viewport.origin == (48, 48))
    // A terminal tick claims it, and the deltas of the last 0.15 s apply.
    viewport.wheelTick(horizontal: 1, vertical: 0, at: 0.01)
    #expect(viewport.origin == (48 - 100, 48 - 50))
    viewport.nativeScroll(deltaXPx: 30, deltaYPx: 40, phase: .changed, momentum: .none, at: 0.02)
    #expect(viewport.origin == (48 - 130, 48 - 90))
    // Pulled past the left edge, it stretches less than the fingers move, then springs back once they lift.
    viewport.nativeScroll(deltaXPx: -1_000, deltaYPx: 0, phase: .changed, momentum: .none, at: 0.03)
    #expect(viewport.origin.x > 48 && viewport.origin.x < 48 + 870)
    viewport.nativeScroll(deltaXPx: 0, deltaYPx: 0, phase: .ended, momentum: .none, at: 0.04)
    #expect(viewport.isAnimating)
    var t = 0.04
    while viewport.step(to: t) { t += 0.008 }
    #expect(viewport.origin.x == 48)
  }

  @Test func aGestureWithThePointerOverThePanePansFromItsFirstEventWithNoTerminalTick() {
    var viewport = wide(height: 3_000)
    viewport.nativeScroll(deltaXPx: 10, deltaYPx: 4, phase: .began, momentum: .none, overPane: true, at: 0)
    #expect(viewport.origin == (48 - 10, 48 - 4))
    viewport.nativeScroll(deltaXPx: 6, deltaYPx: 0, phase: .changed, momentum: .none, overPane: true, at: 0.008)
    #expect(viewport.origin == (48 - 16, 48 - 4))
  }

  @Test func aLongSwipeOverThePaneFollowsTheFingersAndItsMomentumWithoutAnyTick() {
    // A horizontal swipe of 60 events, 10 px each, 8 ms apart, then 40 momentum events, with no terminal tick at all
    // (Rex can take horizontal swipes for its own gesture).
    var viewport = wide()
    var t = 0.0
    var moved: [Double] = []
    viewport.nativeScroll(deltaXPx: 10, deltaYPx: 0, phase: .began, momentum: .none, overPane: true, at: t)
    for _ in 1..<60 {
      t += 0.008
      viewport.nativeScroll(deltaXPx: 10, deltaYPx: 0, phase: .changed, momentum: .none, overPane: true, at: t)
      moved.append(48 - viewport.origin.x)
    }
    viewport.nativeScroll(deltaXPx: 0, deltaYPx: 0, phase: .ended, momentum: .none, overPane: true, at: t)
    #expect(48 - viewport.origin.x == 600)
    // Every event moved it, by its own distance: no pause, no jump.
    #expect(zip(moved, moved.dropFirst()).allSatisfy { $1 - $0 == 10 })
    viewport.nativeScroll(deltaXPx: 8, deltaYPx: 0, phase: .none, momentum: .began, overPane: true, at: t + 0.008)
    for i in 1..<40 {
      viewport.nativeScroll(
        deltaXPx: 8, deltaYPx: 0, phase: .none, momentum: i == 39 ? .ended : .changed, overPane: true,
        at: t + 0.008 * Double(i + 1))
    }
    #expect(48 - viewport.origin.x == 600 + 40 * 8)
  }

  @Test func aGestureWithThePointerElsewhereStillWaitsForATick() {
    var viewport = wide(height: 3_000)
    viewport.nativeScroll(deltaXPx: 10, deltaYPx: 4, phase: .began, momentum: .none, overPane: false, at: 0)
    #expect(viewport.origin == (48, 48))
  }

  @Test func aPlainWheelTickMovesAStepAndShiftOrASidewaysTickMovesSideways() {
    var viewport = wide(height: 3_000)
    viewport.wheelTick(horizontal: 0, vertical: 1, at: 10)
    var t = 10.0
    while viewport.step(to: t) { t += 0.008 }
    #expect(viewport.origin == (48, 48 - 36))
    viewport.wheelTick(horizontal: 1, vertical: 0, at: t + 1)
    t += 1
    while viewport.step(to: t) { t += 0.008 }
    #expect(viewport.origin == (48 - 54, 48 - 36))
  }

  // MARK: Zoom

  @Test func zoomStepsGoThroughTheLevelsFrom25To400Percent() {
    let viewport = wide(width: 400, height: 200)
    #expect(viewport.steppedZoom(from: 1, up: true) == 1.25)
    #expect(viewport.steppedZoom(from: 1, up: false) == 0.8)
    #expect(viewport.steppedZoom(from: 4, up: true) == 4)
    #expect(viewport.steppedZoom(from: 0.25, up: false) == 0.25)
    // From between two levels, to the next one that way.
    #expect(viewport.steppedZoom(from: 1.1, up: true) == 1.25 && viewport.steppedZoom(from: 1.1, up: false) == 1)
    // Held to what the terminal takes.
    #expect(wide().steppedZoom(from: 2, up: true) == 2.5 && wide().steppedZoom(from: 2.5, up: true) == 2.5)
  }

  @Test func zoomingKeepsThePointAtTheCentreOfTheView() {
    var viewport = wide(width: 2_000, height: 1_500)
    viewport.beginDrag()
    viewport.drag(byX: -300, y: -200)
    viewport.endDrag()
    // The picture's point at the view's centre, as a share of the picture.
    func centreShare(_ v: DiagramViewport) -> (Double, Double) {
      ((800 - v.origin.x) / Double(v.imageSize.widthPx), (500 - v.origin.y) / Double(v.imageSize.heightPx))
    }
    let before = centreShare(viewport)
    viewport.setZoom(1.5)
    #expect(viewport.zoom == 1.5 && viewport.imageSize == (3_000, 2_250))
    let after = centreShare(viewport)
    #expect(abs(after.0 - before.0) * 3_000 <= 1 && abs(after.1 - before.1) * 2_250 <= 1)
    viewport.setZoom(0.8)
    let smaller = centreShare(viewport)
    #expect(abs(smaller.0 - before.0) * 1_600 <= 1 && abs(smaller.1 - before.1) * 1_200 <= 1)
  }

  @Test func zoomingOutUntilThePictureFitsCentresIt() {
    var viewport = wide(height: 3_000)
    viewport.beginDrag()
    viewport.drag(byX: -1_000, y: -800)
    viewport.setZoom(0.25)
    // 1,000 x 750: its canvas fits, so it is centred whatever was shown before.
    #expect(viewport.origin == (300, 125))
  }

  @Test func fitShowsTheWholePictureWithItsMarginsButNeverZoomsPast100Percent() {
    let viewport = wide()
    // (1,600 - 96) / 4,000 across, (1,000 - 96) / 600 down.
    #expect(viewport.fittingZoom == 1_504.0 / 4_000)
    let small = wide(width: 400, height: 200)
    #expect(small.fittingZoom == 1)
    // Never below 25 %.
    #expect(wide(width: 9_000, height: 200).fittingZoom == 0.25)
  }

  @Test func aResizedViewHoldsThePictureToItsCanvas() {
    var viewport = wide()
    viewport.beginDrag()
    viewport.drag(byX: -100_000, y: 0)
    viewport.endDrag()
    viewport.resize(viewWidthPx: 3_000, viewHeightPx: 1_000)
    #expect(viewport.origin.x + 4_000 == 3_000 - 48)
    viewport.resize(viewWidthPx: 5_000, viewHeightPx: 1_000)
    #expect(viewport.origin.x == 500)
  }

  // MARK: Placing

  @Test func theShownPartIsCutToTheView() throws {
    var viewport = wide()
    let whole = try #require(viewport.placement(viewLeftPx: 0, viewTopPx: 60))
    #expect(whole == DiagramPlacement(sourceX: 0, sourceY: 0, widthPx: 1_552, heightPx: 600, paneX: 48, paneY: 260))
    viewport.beginDrag()
    viewport.drag(byX: -1_000, y: 0)
    let panned = try #require(viewport.placement(viewLeftPx: 0, viewTopPx: 60))
    #expect(panned == DiagramPlacement(sourceX: 952, sourceY: 0, widthPx: 1_600, heightPx: 600, paneX: 0, paneY: 260))
  }
}
