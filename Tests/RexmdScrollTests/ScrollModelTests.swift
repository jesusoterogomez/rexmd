import RexmdScroll
import Testing

func model() -> ScrollModel { var m = ScrollModel(); m.maxOffset = 10_000; m.viewHeight = 1800; m.rowHeight = 30; return m }

/// Steps `m` every 8 ms from `t` until it rests, and returns the time of the last step. Records an issue if it is
/// still moving after `limit` seconds.
@discardableResult func settle(
  _ m: inout ScrollModel, from t: Double, limit: Double = 5, each: (Double) -> Void = { _ in }
) -> Double {
  let start = t
  var t = t
  while m.step(to: t) {
    each(m.offset)
    t += 0.008
    if t > start + limit {
      Issue.record("still moving \(limit) s after \(start)")
      break
    }
  }
  return t
}

/// Claims a native finger gesture at time `t` with a delta of `delta` and a tick in the same direction 10 ms later.
func claim(_ m: inout ScrollModel, delta: Double, at t: Double) {
  m.nativeScroll(deltaPx: delta, phase: .began, momentum: .none, at: t)
  m.wheelTick(direction: delta < 0 ? -1 : 1, at: t + 0.01)
}

@Suite struct ScrollModelTests {
  // MARK: basics

  @Test func unclaimedGestureDoesNotMove() {
    var m = model()
    m.nativeScroll(deltaPx: 40, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 40, phase: .changed, momentum: .none, at: 0.016)
    #expect(m.offset == 0)
  }

  @Test func tickClaimsAndAppliesTheBacklog() {
    var m = model()
    m.nativeScroll(deltaPx: 40, phase: .began, momentum: .none, at: 0)
    m.wheelTick(direction: 1, at: 0.02)
    #expect(m.offset == 40)
    m.nativeScroll(deltaPx: 25, phase: .changed, momentum: .none, at: 0.03)
    #expect(m.offset == 65)
    m.nativeScroll(deltaPx: 10, phase: .none, momentum: .changed, at: 0.2)  // momentum stays claimed
    #expect(m.offset == 75)
  }

  @Test func aGestureKnownToBeOverThePaneMovesFromItsFirstEventAndIsNeverLetGo() {
    var m = model()
    m.nativeScroll(deltaPx: 40, phase: .began, momentum: .none, overPane: true, at: 0)
    #expect(m.offset == 40 && m.isGestureClaimed)
    // Two seconds of fingers with no tick: every delta still moves the page.
    for i in 1...250 { m.nativeScroll(deltaPx: 2, phase: .changed, momentum: .none, overPane: true, at: Double(i) * 0.008) }
    #expect(m.offset == 540)
    // An event with no pointer report follows the tick rule, but one from the same gesture after a known one is still
    // claimed.
    m.nativeScroll(deltaPx: 2, phase: .changed, momentum: .none, at: 2.01)
    #expect(m.offset == 542)
  }

  @Test func anUnclaimedBacklogIsAppliedWhenThePointerIsFoundOverThePane() {
    var m = model()
    m.nativeScroll(deltaPx: 30, phase: .began, momentum: .none, at: 0)
    #expect(m.offset == 0)
    m.nativeScroll(deltaPx: 10, phase: .changed, momentum: .none, overPane: true, at: 0.01)
    #expect(m.offset == 40)
  }

  @Test func releasedWhenPointerLeaves() {
    var m = model()
    m.nativeScroll(deltaPx: 10, phase: .began, momentum: .none, at: 0)
    m.wheelTick(direction: 1, at: 0.01)
    for i in 1...10 { m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: 0.4 + Double(i) * 0.016) }
    let stopped = m.offset
    m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: 0.7)
    #expect(m.offset == stopped)
    #expect(stopped < 10 + 200)
  }

  @Test func ticksAloneUseTheSpring() {
    var m = model()
    m.wheelTick(direction: 1, at: 0)
    #expect(m.offset == 0)
    var t = 0.0
    while m.step(to: t) { t += 0.008 }
    #expect(abs(m.offset - 30) < 0.5)
    #expect(t < 0.6)
  }

  @Test func rubberBandAtTheTopAndSpringBack() {
    var m = model()
    m.nativeScroll(deltaPx: -1, phase: .began, momentum: .none, at: 0)
    m.wheelTick(direction: -1, at: 0.01)
    m.nativeScroll(deltaPx: -300, phase: .changed, momentum: .none, at: 0.02)
    #expect(m.offset < 0 && m.offset > -300)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.03)
    var t = 0.03
    while m.step(to: t) { t += 0.008 }
    #expect(m.offset == 0)
  }

  @Test func momentumStopsAtTheEdge() {
    var m = model(); m.jump(to: 9_990, animated: false)
    m.nativeScroll(deltaPx: 1, phase: .began, momentum: .none, at: 0)
    m.wheelTick(direction: 1, at: 0.01)
    m.nativeScroll(deltaPx: 500, phase: .none, momentum: .changed, at: 0.02)
    #expect(m.offset == 10_000)
  }

  @Test func springNeverOvershootsBounds() {
    var m = model()
    m.scroll(byPx: -500)
    var t = 0.0
    while m.step(to: t) { t += 0.008; #expect(m.offset >= 0) }
  }

  // MARK: claiming and releasing

  @Test func neverReleasedWhileTicksKeepArriving() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    var expected = 10.0
    var t = 0.02
    var nextTick = 0.1
    while t < 1.5 {  // 1,860 px, far more than 4 rows, over 1.5 s; a tick every 0.1 s
      m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: t)
      expected += 20
      if t >= nextTick { m.wheelTick(direction: 1, at: t + 0.001); nextTick += 0.1 }
      t += 0.016
    }
    #expect(m.offset == expected)
    #expect(m.isGestureClaimed)
  }

  @Test func notReleasedBeforeFourRowsHaveMoved() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    // Long after the tick, but only 4 rows (120 px, not more) of movement: still claimed.
    for i in 0..<6 { m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: 1 + Double(i) * 0.016) }
    #expect(m.offset == 130)
    #expect(m.isGestureClaimed)
    m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: 1.2)
    #expect(m.offset == 130)
    #expect(!m.isGestureClaimed)
  }

  @Test func newGestureStartsUnclaimed() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    #expect(m.isGestureClaimed)
    m.nativeScroll(deltaPx: 50, phase: .began, momentum: .none, at: 2)
    #expect(!m.isGestureClaimed)
    #expect(m.offset == 10)
  }

  @Test func oldMomentumDoesNotMoveThePageAfterANewGestureBegan() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.05)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .began, at: 0.06)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .changed, at: 0.07)
    #expect(m.offset == 70)
    // A new gesture begins while the old momentum is still arriving.
    m.nativeScroll(deltaPx: 5, phase: .began, momentum: .none, at: 0.08)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .changed, at: 0.085)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .changed, at: 0.09)
    #expect(m.offset == 70)
    // A tick claims the new gesture: only its own delta is applied.
    m.nativeScroll(deltaPx: 5, phase: .changed, momentum: .none, at: 0.1)
    m.wheelTick(direction: 1, at: 0.105)
    #expect(m.offset == 80)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .changed, at: 0.11)  // still the old momentum
    #expect(m.offset == 80)
    // The new gesture's own momentum, after its fingers lift, moves the page.
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.12)
    m.nativeScroll(deltaPx: 15, phase: .none, momentum: .began, at: 0.13)
    #expect(m.offset == 95)
  }

  @Test func aStaleUnclaimedTotalIsNotApplied() {
    // A mouse whose driver sends precise deltas with no gesture phase, used over another pane.
    var m = model()
    for i in 0..<200 { m.nativeScroll(deltaPx: 15, phase: .none, momentum: .none, at: Double(i) * 0.016) }
    #expect(m.offset == 0)
    // Five seconds later, over this pane: one event and a tick.
    m.nativeScroll(deltaPx: 15, phase: .none, momentum: .none, at: 8.2)
    m.wheelTick(direction: 1, at: 8.21)
    #expect(abs(m.offset - 15) <= 15)
  }

  @Test func aSlowFirstTickStillAppliesTheWholeBacklog() {
    var m = model()
    m.nativeScroll(deltaPx: 8, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 9, phase: .changed, momentum: .none, at: 0.008)
    m.nativeScroll(deltaPx: 10, phase: .changed, momentum: .none, at: 0.016)
    m.wheelTick(direction: 1, at: 0.02)
    #expect(m.offset == 27)
  }

  @Test func aReleasedGestureClaimedAgainAppliesOnlyTheLatestDeltas() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    var t = 0.5
    while m.isGestureClaimed {  // the pointer leaves: released after more than 4 rows with no tick
      m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: t)
      t += 0.016
    }
    let released = m.offset
    #expect(released == 130)
    #expect(!m.isGestureClaimed)
    // One second more over another pane, then back over this one.
    var unclaimed: [Double] = []
    let back = t + 1
    while t < back {
      m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: t)
      unclaimed.append(t)
      t += 0.016
    }
    #expect(m.offset == released)
    let tick = t
    m.wheelTick(direction: 1, at: tick)
    let recent = unclaimed.filter { tick - $0 < 0.15 }.count
    #expect(recent > 0 && recent < 10)
    #expect(m.offset == released + 20 * Double(recent))
  }

  // MARK: the spring

  @Test func aFastRunOfTicksIsStifferAndNeverOvershoots() {
    // One tick: the time from the tick to rest.
    var single = model()
    single.wheelTick(direction: 1, at: 0)
    let singleRest = settle(&single, from: 0)
    // Eight ticks 10 ms apart (100 per second): the time from the last tick to rest.
    var run = model()
    var maxSeen = 0.0
    var previous = 0.0
    var monotonic = true
    var t = 0.0
    for i in 0..<8 {
      run.wheelTick(direction: 1, at: Double(i) * 0.01)
      while t < Double(i + 1) * 0.01 {
        _ = run.step(to: t)
        maxSeen = max(maxSeen, run.offset); monotonic = monotonic && run.offset >= previous; previous = run.offset
        t += 0.002
      }
    }
    let lastTick = 0.07
    let runRest = settle(&run, from: t) {
      maxSeen = max(maxSeen, $0); monotonic = monotonic && $0 >= previous; previous = $0
    }
    #expect(run.offset == 240)
    #expect(maxSeen <= 240)
    #expect(monotonic)
    #expect(runRest - lastTick < singleRest)  // fails with a constant omega of 16
  }

  @Test func slowTicksNeverOvershootEither() {
    var m = model()
    var maxSeen = 0.0
    var t = 0.0
    for i in 0..<10 {
      m.wheelTick(direction: 1, at: Double(i) * 0.09)
      while t < Double(i + 1) * 0.09 { _ = m.step(to: t); maxSeen = max(maxSeen, m.offset); t += 0.008 }
    }
    settle(&m, from: t) { maxSeen = max(maxSeen, $0) }
    #expect(m.offset == 300)
    #expect(maxSeen <= 300)
  }

  @Test func keysAndJumpsAnimateWithinTheBounds() {
    var m = model()
    m.scroll(byPx: 900)
    #expect(m.offset == 0)
    #expect(m.isAnimating)
    settle(&m, from: 0)
    #expect(m.offset == 900)
    m.jump(to: 50_000, animated: true)
    var maxSeen = 0.0
    settle(&m, from: 10) { maxSeen = max(maxSeen, $0) }
    #expect(m.offset == 10_000)
    #expect(maxSeen <= 10_000)
    m.jump(to: 42, animated: false)
    #expect(m.offset == 42)
    #expect(!m.isAnimating)
  }

  @Test func aLongGapBetweenStepsIsCapped() {
    // The interval simulated by one step is capped, so a step after minutes of idling does the same work, and gives
    // the same result, as a step of the cap itself (1/30 s).
    var a = model(), b = model()
    a.scroll(byPx: 3000); b.scroll(byPx: 3000)
    _ = a.step(to: 0); _ = b.step(to: 0)
    _ = a.step(to: 1e9); _ = b.step(to: 1.0 / 30)
    #expect(a.offset.bitPattern == b.offset.bitPattern)
    #expect(a.offset > 0 && a.offset < 3000)
    settle(&a, from: 1e9)
    #expect(a.offset == 3000)
  }

  @Test func motionStartedLongAfterTheLastStepStartsSmoothly() {
    var m = model()
    _ = m.step(to: 0)
    m.wheelTick(direction: 1, at: 600)  // after ten idle minutes
    _ = m.step(to: 600.008)
    #expect(m.offset > 0 && m.offset < 3)  // 8 ms of animation, not a capped 1/30 s
  }

  @Test func outOfOrderTimesNeverMoveBackwards() {
    var m = model()
    m.wheelTick(direction: 1, at: 1.0)
    _ = m.step(to: 1.0)
    _ = m.step(to: 1.05)
    let at105 = m.offset
    _ = m.step(to: 1.02)  // an earlier time simulates nothing
    #expect(m.offset == at105)
    _ = m.step(to: 1.06)
    #expect(m.offset > at105)
    // A native event stamped before the latest tick, and a tick stamped before the latest native event.
    var g = model()
    g.nativeScroll(deltaPx: 10, phase: .began, momentum: .none, at: 5.0)
    g.wheelTick(direction: 1, at: 4.99)
    #expect(g.offset == 10)
    g.nativeScroll(deltaPx: 10, phase: .changed, momentum: .none, at: 4.98)
    #expect(g.offset == 20)
    settle(&g, from: 4.9)
    #expect(g.offset == 20)
  }

  // MARK: rubber band

  @Test func rubberBandIsMonotonicAndBounded() {
    #expect(rubberBand(0, dimension: 1800) == 0)
    #expect(rubberBand(100, dimension: 1800) == (100 * 0.55 * 1800) / (1800 + 0.55 * 100))
    var previous = 0.0
    var d = 0.5
    while d < 1e7 {
      let r = rubberBand(d, dimension: 1800)
      #expect(r > previous && r < 1800)
      previous = r
      d *= 1.1
    }
    for huge in [1e300, Double.greatestFiniteMagnitude, .infinity] {
      let r = rubberBand(huge, dimension: 1800)
      #expect(r.isFinite && r <= 1800 && r > 1799)
    }
    #expect(rubberBand(100, dimension: 0) == 0)
    #expect(rubberBand(-100, dimension: 1800) == 0)
    #expect(rubberBand(.nan, dimension: 1800) == 0)
  }

  @Test func rubberBandAtTheBottomAndMomentumDoesNotPushFurther() {
    var m = model(); m.jump(to: 10_000, animated: false)
    claim(&m, delta: 200, at: 0)
    m.nativeScroll(deltaPx: 200, phase: .changed, momentum: .none, at: 0.02)
    let stretched = m.offset
    #expect(stretched > 10_000 && stretched < 10_400)
    #expect(m.clampedOffset == 10_000)
    #expect(m.overscroll == stretched - 10_000)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.03)
    m.nativeScroll(deltaPx: 100, phase: .none, momentum: .began, at: 0.04)
    #expect(m.offset <= stretched)
    var t = 0.04
    while m.step(to: t) {
      t += 0.008
      #expect(m.offset >= 10_000)
      m.nativeScroll(deltaPx: 50, phase: .none, momentum: .changed, at: t)
    }
    #expect(m.offset == 10_000)
    m.nativeScroll(deltaPx: 50, phase: .none, momentum: .changed, at: t + 0.01)
    #expect(m.offset == 10_000)
  }

  @Test func draggingBackFromTheBandMovesInsideAgain() {
    var m = model()
    claim(&m, delta: -100, at: 0)
    #expect(m.offset < 0)
    m.nativeScroll(deltaPx: 400, phase: .changed, momentum: .none, at: 0.02)
    #expect(abs(m.offset - 300) < 1e-6)
  }

  @Test func releasedWhileStretchedSpringsBack() {
    var m = model()
    claim(&m, delta: -100, at: 0)
    for i in 0..<10 { m.nativeScroll(deltaPx: -20, phase: .changed, momentum: .none, at: 1 + Double(i) * 0.016) }
    #expect(!m.isGestureClaimed)
    #expect(m.offset < 0)
    #expect(m.isAnimating)
    settle(&m, from: 1.2)
    #expect(m.offset == 0)
  }

  // MARK: explicit commands during a gesture or a spring-back

  @Test func keysDuringAClaimedGestureThenTheGestureTakesOver() {
    var m = model(); m.jump(to: 1000, animated: false)
    claim(&m, delta: 10, at: 0)
    #expect(m.offset == 1010)
    m.scroll(byPx: 300)  // the latest command wins: the spring runs from 1010 toward 1310
    _ = m.step(to: 0.02)
    _ = m.step(to: 0.06)
    let during = m.offset
    #expect(during > 1010 && during < 1310)
    m.nativeScroll(deltaPx: 5, phase: .changed, momentum: .none, at: 0.07)  // the gesture takes over from there
    #expect(m.offset == during + 5)
    #expect(!m.isAnimating)
  }

  @Test func keysDuringASpringBackCancelTheBand() {
    var m = model()
    claim(&m, delta: -200, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.02)
    _ = m.step(to: 0.02)
    _ = m.step(to: 0.03)
    #expect(m.offset < 0)
    m.scroll(byPx: 90)  // from the edge the page is returning to, never further out
    var previous = m.offset
    var monotonic = true
    settle(&m, from: 0.04) { monotonic = monotonic && $0 >= previous; previous = $0 }
    #expect(monotonic)
    #expect(m.offset == 90)
  }

  @Test func animatedJumpDuringAGestureAndInstantJumpDuringASpringBack() {
    var m = model()
    claim(&m, delta: 10, at: 0)
    m.jump(to: 5000, animated: true)
    settle(&m, from: 0.02)
    #expect(m.offset == 5000)
    var s = model()
    claim(&s, delta: -200, at: 0)
    s.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.02)
    #expect(s.isAnimating)
    s.jump(to: 700, animated: false)
    #expect(s.offset == 700)
    #expect(!s.isAnimating)
    let moving = s.step(to: 0.05)
    #expect(!moving)
    #expect(s.offset == 700)
  }

  // MARK: bounds that change

  @Test func maxOffsetBelowTheOffsetClampsOrAnimatesBack() {
    var m = model(); m.jump(to: 9000, animated: false)
    m.maxOffset = 5000
    #expect(m.offset == 5000)
    var s = model()
    s.jump(to: 9000, animated: true)
    for i in 0...25 { _ = s.step(to: Double(i) * 0.008) }
    #expect(s.offset > 3000)
    s.maxOffset = 3000
    settle(&s, from: 0.208)
    #expect(s.offset == 3000)
    var g = model(); g.jump(to: 9000, animated: false)
    claim(&g, delta: 10, at: 0)
    g.maxOffset = 4000  // fingers down: the gesture is re-based on the new bottom
    #expect(g.offset == 4000)
    g.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.02)
    settle(&g, from: 0.02)
    #expect(g.offset == 4000)
  }

  /// Layout finding more page during a pull past the bottom moves the bottom down: the page stays under the fingers.
  @Test func growingMaxOffsetDuringAPullKeepsThePage() {
    var m = model(); m.jump(to: 10_000, animated: false)
    claim(&m, delta: 10, at: 0)
    for i in 1...10 { m.nativeScroll(deltaPx: 30, phase: .changed, momentum: .none, at: 0.02 + Double(i) * 0.008) }
    let pulled = m.offset
    #expect(pulled > 10_000)
    m.maxOffset = 10_000 + (pulled - 10_000) / 2
    #expect(m.offset == pulled)
  }

  @Test func shrinkingMaxOffsetWithFingersDownLeavesNoBigGap() {
    var m = model(); m.jump(to: 9000, animated: false)
    claim(&m, delta: 10, at: 0)
    m.maxOffset = 0
    #expect(m.overscroll <= 0.1 * m.viewHeight)
    // Further finger movement stretches smoothly from there: each event adds less than its own delta.
    var previous = m.offset
    for i in 1...20 {
      m.nativeScroll(deltaPx: 20, phase: .changed, momentum: .none, at: 0.02 + Double(i) * 0.008)
      #expect(m.offset > previous && m.offset - previous < 20)
      previous = m.offset
    }
    #expect(abs(m.overscroll - rubberBand(400, dimension: 1800)) < 1e-6)
    // Setting the same bounds again, as the viewer may every frame, leaves a stretch alone.
    let stretched = m.offset
    m.maxOffset = 0
    m.viewHeight = 1800
    #expect(m.offset == stretched)
  }

  @Test func shrinkingTheViewWithFingersDownLeavesNoBigGap() {
    var m = model()
    claim(&m, delta: -10, at: 0)
    for i in 1...50 { m.nativeScroll(deltaPx: -100, phase: .changed, momentum: .none, at: 0.02 + Double(i) * 0.004) }
    #expect(m.isGestureClaimed)
    #expect(m.overscroll < -600)
    m.viewHeight = 300
    #expect(abs(m.overscroll) <= 0.1 * m.viewHeight)
    m.nativeScroll(deltaPx: -20, phase: .changed, momentum: .none, at: 0.25)
    #expect(m.overscroll < 0 && m.overscroll > -20)
  }

  @Test func pullingAtTheTopSurvivesAGrowingPage() {
    var m = model()
    claim(&m, delta: -200, at: 0)
    let stretched = m.offset
    #expect(stretched < 0)
    m.maxOffset = 12_000  // layout of a long document still running: the top edge has not moved
    #expect(m.offset == stretched)
  }

  @Test func maxOffsetGrowingAtTheBottomDoesNotMove() {
    var m = model(); m.jump(to: 10_000, animated: false)
    m.maxOffset = 20_000
    #expect(m.offset == 10_000)
    let moving = m.step(to: 1)
    #expect(!moving)
    #expect(m.offset == 10_000)
    var s = model(); s.jump(to: 10_000, animated: true)
    settle(&s, from: 0)
    s.maxOffset = 12_000
    let stillMoving = s.step(to: 10)
    #expect(!stillMoving)
    #expect(s.offset == 10_000)
  }

  @Test func aPageShorterThanTheView() {
    var m = model(); m.maxOffset = 0
    m.wheelTick(direction: 1, at: 0)
    m.scroll(byPx: 500)
    m.jump(to: 500, animated: true)
    settle(&m, from: 0)
    #expect(m.offset == 0)
    claim(&m, delta: 100, at: 10)
    #expect(m.offset > 0 && m.offset < 100)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 10.02)
    m.nativeScroll(deltaPx: 100, phase: .none, momentum: .began, at: 10.03)
    settle(&m, from: 10.03)
    #expect(m.offset == 0)
    claim(&m, delta: -100, at: 20)
    #expect(m.offset < 0 && m.offset > -100)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 20.02)
    settle(&m, from: 20.02)
    #expect(m.offset == 0)
    m.nativeScroll(deltaPx: 100, phase: .began, momentum: .none, at: 30)
    m.wheelTick(direction: 1, at: 30.01)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 30.02)
    settle(&m, from: 30.02)
    m.nativeScroll(deltaPx: 300, phase: .none, momentum: .began, at: 31)
    #expect(m.offset == 0)
  }

  @Test func zeroSizesAndNonFiniteInputsStayFinite() {
    var m = ScrollModel()  // every size 0
    m.wheelTick(direction: 1, at: 0)
    m.scroll(byPx: 100)
    claim(&m, delta: 100, at: 1)
    claim(&m, delta: -100, at: 2)
    m.nativeScroll(deltaPx: .nan, phase: .changed, momentum: .none, at: 2.02)
    m.nativeScroll(deltaPx: .infinity, phase: .changed, momentum: .none, at: .nan)
    settle(&m, from: 3)
    #expect(m.offset == 0)
    var n = model()
    n.maxOffset = .nan
    n.viewHeight = .infinity
    n.rowHeight = -5
    #expect(n.maxOffset == 10_000 && n.viewHeight == 1800 && n.rowHeight == 0)
    n.scroll(byPx: .infinity)
    n.scroll(byPx: .nan)
    n.jump(to: .nan, animated: false)
    n.jump(to: -.infinity, animated: true)
    claim(&n, delta: .greatestFiniteMagnitude, at: 0)
    #expect(n.offset.isFinite)
    n.nativeScroll(deltaPx: .greatestFiniteMagnitude, phase: .changed, momentum: .none, at: 0.02)
    #expect(n.offset.isFinite && n.offset <= 10_000 + 1800)
    n.nativeScroll(deltaPx: -.greatestFiniteMagnitude, phase: .changed, momentum: .none, at: 0.03)
    n.nativeScroll(deltaPx: -.greatestFiniteMagnitude, phase: .changed, momentum: .none, at: 0.04)
    #expect(n.offset.isFinite && n.offset >= -1800)
    n.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.05)
    settle(&n, from: 0.05) { #expect($0.isFinite) }
    #expect(n.offset == 0)
  }

  // MARK: rest and determinism

  @Test func everyMotionComesToRestAndStaysThere() {
    var scenarios: [(String, ScrollModel, Double)] = []
    var tick = model(); tick.wheelTick(direction: 1, at: 0); scenarios.append(("tick", tick, 0))
    var key = model(); key.scroll(byPx: 1200); scenarios.append(("key", key, 0))
    var jump = model(); jump.jump(to: 7000, animated: true); scenarios.append(("jump", jump, 0))
    var lift = model(); claim(&lift, delta: -300, at: 0)
    lift.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.02); scenarios.append(("lift", lift, 0.02))
    var release = model(); claim(&release, delta: -300, at: 0)
    for i in 0..<10 { release.nativeScroll(deltaPx: -20, phase: .changed, momentum: .none, at: 1 + Double(i) * 0.016) }
    scenarios.append(("release", release, 1.2))
    var momentum = model(); claim(&momentum, delta: -300, at: 0)
    momentum.nativeScroll(deltaPx: -40, phase: .none, momentum: .began, at: 0.02)  // stretched: springs back
    scenarios.append(("momentum", momentum, 0.02))
    for (name, scenario, start) in scenarios {
      var m = scenario
      let end = settle(&m, from: start)
      #expect(end < start + 3, "\(name) did not rest within 3 s")
      #expect(m.offset >= 0 && m.offset <= 10_000, "\(name)")
      let rested = m.offset.bitPattern
      for later in [end, end + 0.008, end + 1, end + 1000] {
        let moving = m.step(to: later)
        #expect(!moving, "\(name)")
        #expect(m.offset.bitPattern == rested, "\(name)")
      }
    }
  }

  @Test func theSameInputsGiveTheSameOffsets() {
    func run() -> [UInt64] {
      var m = model()
      var offsets: [UInt64] = []
      var t = 0.0
      func frame() { _ = m.step(to: t); offsets.append(m.offset.bitPattern); t += 0.0083 }
      for i in 0..<5 { m.wheelTick(direction: 1, at: t); frame(); if i % 2 == 0 { frame() } }
      for _ in 0..<30 { frame() }
      m.scroll(byPx: 1700.5)
      for _ in 0..<20 { frame() }
      m.nativeScroll(deltaPx: -3, phase: .began, momentum: .none, at: t)
      m.wheelTick(direction: -1, at: t + 0.004)
      for i in 0..<40 { m.nativeScroll(deltaPx: -37.25 - Double(i), phase: .changed, momentum: .none, at: t); frame() }
      m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: t)
      for i in 0..<30 { m.nativeScroll(deltaPx: -20 + Double(i), phase: .none, momentum: .changed, at: t); frame() }
      for _ in 0..<200 { frame() }
      return offsets
    }
    let first = run(), second = run()
    #expect(first == second)
    #expect(Set(first).count > 50)
  }
}
