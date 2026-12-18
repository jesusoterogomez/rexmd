import Testing

@testable import RexmdScroll

/// A wide block's sideways motion: the trackpad 1:1 with the system's momentum, a rubber band at both ends, the page's
/// spring back, a bounce for momentum that runs into an end, and the wheel's short ease.
@Suite struct SidewaysMotionTests {
  /// A block that scrolls 1,000 px, at offset `offset`, with a 120 px band (60 pt at scale 2).
  func motion(at offset: Double = 500) -> SidewaysMotion {
    SidewaysMotion(offsetPx: offset, rangePx: 1_000, limitPx: 120)
  }

  /// Steps `motion` every 8 ms from `start` until it rests (at most `seconds`), and returns every stretch it showed.
  @discardableResult
  func settle(_ motion: inout SidewaysMotion, from start: Double, seconds: Double = 2) -> [Double] {
    var stretches: [Double] = []
    var t = start
    while motion.isAnimating, t < start + seconds {
      t += 0.008
      _ = motion.step(to: t)
      stretches.append(motion.stretch)
    }
    return stretches
  }

  @Test func theFingersMoveTheBlockOneToOneWithNoRounding() {
    var m = motion()
    m.nativeScroll(deltaPx: 3.5, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 3.25, phase: .changed, momentum: .none, at: 0.008)
    m.nativeScroll(deltaPx: -10, phase: .changed, momentum: .none, at: 0.016)
    #expect(m.offset == 496.75)
    #expect(m.stretch == 0)
    #expect(!m.isAnimating)
  }

  @Test func pastAnEndTheFingersMeetThePagesRubberBand() {
    var m = motion(at: 990)
    m.nativeScroll(deltaPx: 10, phase: .began, momentum: .none, at: 0)
    #expect(m.offset == 1_000 && m.stretch == 0)
    m.nativeScroll(deltaPx: 50, phase: .changed, momentum: .none, at: 0.008)
    #expect(m.offset == 1_000)
    #expect(abs(m.stretch - rubberBand(50, dimension: 120)) < 1e-9)
    m.nativeScroll(deltaPx: 30, phase: .changed, momentum: .none, at: 0.016)
    #expect(abs(m.stretch - rubberBand(80, dimension: 120)) < 1e-9)
    // Back the other way the stretch unwinds along the same curve, then the block moves again.
    m.nativeScroll(deltaPx: -100, phase: .changed, momentum: .none, at: 0.024)
    #expect(abs(m.offset - 980) < 1e-9 && m.stretch == 0)
  }

  @Test func theStartStretchesTheOtherWay() {
    var m = motion(at: 5)
    m.nativeScroll(deltaPx: -45, phase: .began, momentum: .none, at: 0)
    #expect(m.offset == 0)
    #expect(abs(m.stretch + rubberBand(40, dimension: 120)) < 1e-9)
  }

  @Test func theStretchIsCappedBelowTheLimitHoweverFarTheFingersGo() {
    var m = motion(at: 1_000)
    m.nativeScroll(deltaPx: 1, phase: .began, momentum: .none, at: 0)
    for i in 1...200 { m.nativeScroll(deltaPx: 400, phase: .changed, momentum: .none, at: 0.008 * Double(i)) }
    #expect(m.stretch > 100 && m.stretch < 120)
  }

  @Test func liftingTheFingersSpringsBackToExactlyTheEnd() {
    var m = motion(at: 1_000)
    m.nativeScroll(deltaPx: 200, phase: .began, momentum: .none, at: 0)
    let pulled = m.stretch
    #expect(pulled > 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.01)
    #expect(m.isAnimating)
    let stretches = settle(&m, from: 0.01)
    #expect(!m.isAnimating)
    #expect(m.offset == 1_000 && m.stretch == 0)
    // Straight back, never past the end, within about half a second.
    #expect(stretches.allSatisfy { $0 >= 0 && $0 <= pulled })
    #expect(zip(stretches, stretches.dropFirst()).allSatisfy { $1 <= $0 })
    #expect(stretches.count < 70)
  }

  @Test func theSpringBackIsThePagesSpring() {
    var block = motion(at: 0)
    block.nativeScroll(deltaPx: -100, phase: .began, momentum: .none, at: 0)
    block.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0)
    var page = ScrollModel()
    page.maxOffset = 5_000
    page.viewHeight = 120
    page.rowHeight = 30
    page.nativeScroll(deltaPx: -100, phase: .began, momentum: .none, overPane: true, at: 0)
    page.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, overPane: true, at: 0)
    #expect(abs(block.stretch - page.overscroll) < 1e-9)
    for i in 1...20 {
      _ = block.step(to: 0.008 * Double(i))
      _ = page.step(to: 0.008 * Double(i))
      #expect(abs(block.stretch - page.overscroll) < 1e-6)
    }
  }

  @Test func momentumMovesTheBlockOneToOne() {
    var m = motion()
    m.nativeScroll(deltaPx: 10, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.01)
    m.nativeScroll(deltaPx: 30, phase: .none, momentum: .began, at: 0.02)
    m.nativeScroll(deltaPx: 20.5, phase: .none, momentum: .changed, at: 0.03)
    #expect(m.offset == 560.5 && m.stretch == 0)
  }

  /// Sends momentum of `deltaPx` every 8 ms toward the end, from offset 900, and returns the motion once it hit.
  func momentumIntoTheEnd(deltaPx: Double) -> (SidewaysMotion, Double) {
    var m = motion(at: 900)
    m.nativeScroll(deltaPx: 1, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.008)
    var t = 0.008
    while !m.isAnimating, t < 1 {
      t += 0.008
      m.nativeScroll(deltaPx: deltaPx, phase: .none, momentum: t < 0.02 ? .began : .changed, at: t)
    }
    return (m, t)
  }

  @Test func momentumThatRunsIntoAnEndBouncesAndComesBackToRest() {
    var (m, t) = momentumIntoTheEnd(deltaPx: 24)  // 3,000 px/s
    #expect(m.offset == 1_000)
    #expect(m.isAnimating)
    var stretches: [Double] = []
    while m.isAnimating, t < 3 {
      t += 0.008
      // Momentum keeps arriving from the system meanwhile: it neither pushes nor starts another bounce.
      m.nativeScroll(deltaPx: 20, phase: .none, momentum: .changed, at: t)
      _ = m.step(to: t)
      stretches.append(m.stretch)
    }
    let peak = stretches.max() ?? 0
    #expect(peak > 5 && peak < 60)
    #expect(stretches.allSatisfy { $0 >= 0 })
    #expect(m.offset == 1_000 && m.stretch == 0 && !m.isAnimating)
    m.nativeScroll(deltaPx: 20, phase: .none, momentum: .changed, at: t + 0.01)
    #expect(m.offset == 1_000 && m.stretch == 0 && !m.isAnimating)
  }

  @Test func aFasterMomentumBouncesFurtherButStillGently() {
    func peak(_ delta: Double) -> Double {
      var (m, t) = momentumIntoTheEnd(deltaPx: delta)
      var highest = 0.0
      while m.isAnimating, t < 3 {
        t += 0.008
        _ = m.step(to: t)
        highest = max(highest, abs(m.stretch))
      }
      return highest
    }
    let slow = peak(8), fast = peak(40), wild = peak(400)
    #expect(slow > 0 && slow < fast && fast < wild)
    // Never past half the band, however fast.
    #expect(wild < 60)
  }

  @Test func momentumIntoTheStartBouncesTheOtherWay() {
    var m = motion(at: 50)
    m.nativeScroll(deltaPx: -20, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.008)
    m.nativeScroll(deltaPx: -20, phase: .none, momentum: .began, at: 0.016)
    #expect(!m.isAnimating && m.offset == 10)
    m.nativeScroll(deltaPx: -20, phase: .none, momentum: .changed, at: 0.024)
    #expect(m.offset == 0 && m.isAnimating)
    _ = m.step(to: 0.04)
    #expect(m.stretch < 0)
    settle(&m, from: 0.04)
    #expect(m.offset == 0 && m.stretch == 0)
  }

  @Test func momentumAfterFingersLiftedPastTheEndDoesNotMoveTheBlock() {
    var m = motion(at: 1_000)
    m.nativeScroll(deltaPx: 100, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0.008)
    let before = m.stretch
    m.nativeScroll(deltaPx: 40, phase: .none, momentum: .began, at: 0.009)
    #expect(m.stretch == before && m.offset == 1_000)
    settle(&m, from: 0.009)
    m.nativeScroll(deltaPx: -40, phase: .none, momentum: .changed, at: 2.1)
    #expect(m.offset == 1_000 && m.stretch == 0)
  }

  @Test func newFingersTakeTheBlockFromWhereTheSpringHasIt() {
    var m = motion(at: 1_000)
    m.nativeScroll(deltaPx: 200, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: 0, phase: .ended, momentum: .none, at: 0)
    _ = m.step(to: 0.05)
    let shown = m.stretch
    #expect(shown > 0)
    m.nativeScroll(deltaPx: 0, phase: .began, momentum: .none, at: 0.06)
    #expect(m.stretch == shown && !m.isAnimating)
    m.nativeScroll(deltaPx: 1, phase: .changed, momentum: .none, at: 0.07)
    #expect(m.stretch > shown && m.stretch < shown + 1)
  }

  @Test func aWheelStepEasesToItsTargetWithoutPassingIt() {
    var m = motion()
    m.wheel(byPx: 30, at: 0)
    #expect(m.isAnimating)
    _ = m.step(to: 0.008)
    #expect(m.offset > 500 && m.offset < 530)
    var last = m.offset
    var t = 0.008
    while m.isAnimating, t < 1 {
      t += 0.008
      _ = m.step(to: t)
      #expect(m.offset >= last && m.offset <= 530)
      last = m.offset
    }
    #expect(m.offset == 530 && !m.isAnimating)
    // Quick steps add up from the target, not from where the ease has got to.
    m.wheel(byPx: -30, at: 2)
    m.wheel(byPx: -30, at: 2.01)
    settle(&m, from: 2.01)
    #expect(m.offset == 470)
  }

  @Test func aWheelStepStopsAtTheEndWithNoStretch() {
    var m = motion(at: 990)
    m.wheel(byPx: 30, at: 0)
    let stretches = settle(&m, from: 0)
    #expect(m.offset == 1_000)
    #expect(stretches.allSatisfy { $0 == 0 })
  }

  @Test func aHeldDragStretchesPastTheEndAndSpringsBackOnRelease() {
    var m = motion(at: 950)
    #expect(m.unstretchedOffset == 950)
    m.hold(atPx: 1_050)
    #expect(m.offset == 1_000)
    #expect(abs(m.stretch - rubberBand(50, dimension: 120)) < 1e-9)
    #expect(abs(m.unstretchedOffset - 1_050) < 1e-6)
    m.release(velocityPx: 0, at: 0)
    settle(&m, from: 0)
    #expect(m.offset == 1_000 && m.stretch == 0)
  }

  @Test func aReleasedDragCoastsAndBouncesAtTheEnd() {
    var m = motion(at: 800)
    m.release(velocityPx: 2_000, at: 0)
    var t = 0.0, stretches: [Double] = []
    while m.isAnimating, t < 3 {
      t += 0.008
      _ = m.step(to: t)
      stretches.append(m.stretch)
    }
    #expect(stretches.contains { $0 > 0 })
    #expect((stretches.max() ?? 0) < 60)
    #expect(m.offset == 1_000 && m.stretch == 0)
  }

  @Test func aReleasedDragThatStaysInsideCoastsAsBefore() {
    var m = motion(at: 0)
    m.release(velocityPx: 2_000, at: 0)
    settle(&m, from: 0, seconds: 5)
    // About velocity times the coast's decay time.
    #expect(m.offset > 400 && m.offset < 900)
    #expect(m.stretch == 0)
  }

  @Test func stoppingKeepsTheBlockWhereItIsButLetsAStretchSpringBack() {
    var m = motion()
    m.release(velocityPx: 2_000, at: 0)
    _ = m.step(to: 0.05)
    let place = m.offset
    m.stop()
    #expect(!m.isAnimating && m.offset == place)
    m.hold(atPx: 1_100)
    m.stop()
    #expect(m.isAnimating)
    settle(&m, from: 0.05)
    #expect(m.offset == 1_000 && m.stretch == 0)
  }

  @Test func aBlockThatFitsNeverStretches() {
    var m = SidewaysMotion(offsetPx: 0, rangePx: 0, limitPx: 120)
    m.nativeScroll(deltaPx: 100, phase: .began, momentum: .none, at: 0)
    m.hold(atPx: 50)
    #expect(m.offset == 0 && m.stretch == 0)
  }

  @Test func badInputIsIgnored() {
    var m = motion()
    m.nativeScroll(deltaPx: .nan, phase: .began, momentum: .none, at: 0)
    m.nativeScroll(deltaPx: .infinity, phase: .changed, momentum: .none, at: 0.01)
    m.wheel(byPx: .nan, at: 0.02)
    m.hold(atPx: .infinity)
    #expect(m.offset == 500 && m.stretch == 0)
  }
}
