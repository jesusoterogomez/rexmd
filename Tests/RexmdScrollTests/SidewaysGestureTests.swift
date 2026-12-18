import Testing

@testable import RexmdScroll

@Suite struct SidewaysGestureTests {
  /// Feeds `events` (dx, dy, phase, momentum) to `gesture`, over a block that can go sideways unless `canGoSideways`
  /// says otherwise, one every 10 ms from `start`, and returns what each was routed to: [vertical, horizontal].
  func route(
    _ gesture: inout SidewaysGesture, _ events: [(Double, Double, GesturePhase, GesturePhase)],
    canGoSideways: Bool = true, start: Double = 0
  ) -> [[Double]] {
    events.enumerated().map { index, event in
      let routed = gesture.route(
        deltaXPx: event.0, deltaYPx: event.1, phase: event.2, momentum: event.3, canGoSideways: canGoSideways,
        at: start + Double(index) * 0.01)
      return [routed.vertical, routed.horizontal]
    }
  }

  @Test func clearlyHorizontalMeansMoreThanTwiceTheVertical() {
    #expect(SidewaysGesture.isSideways(dx: 10, dy: 4))
    #expect(SidewaysGesture.isSideways(dx: -10, dy: 4.9))
    #expect(!SidewaysGesture.isSideways(dx: 10, dy: 5))
    #expect(!SidewaysGesture.isSideways(dx: 3, dy: -8))
    #expect(!SidewaysGesture.isSideways(dx: 0, dy: 0))
  }

  @Test func aSidewaysGestureIsDecidedOnceAndKeptWithItsMomentum() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let first = route(&g, [(3, 1, .began, .none)])
    // Below the decision distance nothing moves yet.
    #expect(first == [[0, 0]])
    #expect(g.axis == nil)
    let rest = route(
      &g,
      [
        // Decided sideways: what was held back comes out at once.
        (6, 1, .changed, .none),
        // Locked: a later mostly-vertical event still goes sideways, its vertical part dropped.
        (1, 10, .changed, .none), (4, 0, .ended, .none),
        // Momentum follows the gesture.
        (5, 1, .none, .began), (2, 0, .none, .changed),
      ], start: 0.01)
    #expect(rest == [[0, 9], [0, 1], [0, 4], [0, 5], [0, 2]])
    #expect(g.axis == .horizontal)
  }

  @Test func aMostlyVerticalGestureScrollsThePage() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let routed = route(
      &g,
      [
        (2, 3, .began, .none), (1, 6, .changed, .none),
        // Locked vertical: a sideways flick later in the gesture does not move the block.
        (20, 1, .changed, .none), (0, 2, .ended, .none), (9, 1, .none, .changed),
      ])
    #expect(routed == [[0, 0], [9, 0], [1, 0], [2, 0], [1, 0]])
    #expect(g.axis == .vertical)
  }

  @Test func awayFromAWideBlockEveryGestureIsVerticalAtOnce() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    // No delay and no sideways part: exactly what the page got before.
    let away = route(&g, [(3, 1, .began, .none)], canGoSideways: false)
    #expect(away == [[1, 0]])
    #expect(g.axis == .vertical)
    // Decided: reaching a wide block later in the gesture changes nothing.
    let later = route(&g, [(30, 1, .changed, .none)], start: 0.01)
    #expect(later == [[1, 0]])
    let noPhase = route(&g, [(30, 1, .none, .none)], canGoSideways: false, start: 0.5)
    #expect(noPhase == [[1, 0]])
  }

  @Test func fingersLiftingEarlyDecideWithWhatTheyMoved() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let routed = route(&g, [(3, 0, .began, .none), (1, 0, .ended, .none)])
    #expect(routed == [[0, 0], [0, 4]])
    #expect(g.axis == .horizontal)
  }

  @Test func momentumOfASidewaysGestureStaysSidewaysWhileNewFingersTouch() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let routed = route(&g, [(10, 0, .began, .none), (2, 0, .ended, .none), (0, 0, .began, .none), (3, 0, .none, .changed)])
    #expect(routed == [[0, 10], [0, 2], [0, 0], [0, 3]])
  }

  @Test func eventsWithNoPhaseAreRoutedOneByOne() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let routed = route(&g, [(6, 1, .none, .none), (1, 6, .none, .none)])
    #expect(routed == [[0, 6], [6, 0]])
    #expect(g.axis == nil)
  }

  @Test func aTickDuringAGestureClaimsItAndATickAloneScrolls() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    // No trackpad event yet: a plain tick.
    let before = g.tick(at: 0)
    #expect(before)
    _ = route(&g, [(10, 0, .began, .none)], start: 1)
    #expect(!g.isClaimed)
    // Within 0.15 s of the gesture's latest event: it claims instead of scrolling.
    let during = g.tick(at: 1.1)
    #expect(!during)
    #expect(g.isClaimed)
    _ = route(&g, [(10, 0, .changed, .none)], start: 1.2)
    #expect(g.isClaimed)
    // A new gesture starts unclaimed.
    _ = route(&g, [(10, 0, .began, .none)], start: 2)
    #expect(!g.isClaimed)
    // Long after the last event a tick is plain again.
    let after = g.tick(at: 3)
    #expect(after)
  }

  @Test func needsATargetOnlyWhileTheAxisIsOpen() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    #expect(g.needsSidewaysTarget(phase: .began, momentum: .none))
    #expect(g.needsSidewaysTarget(phase: .none, momentum: .none))
    #expect(!g.needsSidewaysTarget(phase: .none, momentum: .changed))
    _ = route(&g, [(1, 0, .began, .none)])
    #expect(g.needsSidewaysTarget(phase: .changed, momentum: .none))
    _ = route(&g, [(10, 0, .changed, .none)], start: 0.01)
    #expect(!g.needsSidewaysTarget(phase: .changed, momentum: .none))
  }

  @Test func saysWhetherEachEventBelongsToASidewaysGestureEvenWhenItMovesNothing() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    _ = route(&g, [(3, 0, .began, .none)])
    // Undecided: nothing sideways yet.
    #expect(!g.routesSideways)
    _ = route(&g, [(6, 0, .changed, .none)], start: 0.01)
    #expect(g.routesSideways)
    // The lift and the momentum's end carry no distance, and still belong to it.
    _ = route(&g, [(0, 0, .ended, .none), (0, 0, .none, .began), (0, 0, .none, .ended)], start: 0.02)
    #expect(g.routesSideways)
    _ = route(&g, [(0, 9, .began, .none), (0, 9, .changed, .none)], start: 0.1)
    #expect(!g.routesSideways)
    // Momentum of the vertical gesture is not sideways.
    _ = route(&g, [(0, 0, .ended, .none), (2, 0, .none, .changed)], start: 0.2)
    #expect(!g.routesSideways)
  }

  @Test func timesGoingBackAndBadDeltasAreSafe() {
    var g = SidewaysGesture(decisionDistancePx: 8)
    let bad = route(&g, [(.nan, .infinity, .began, .none)], start: 5)
    #expect(bad == [[0, 0]])
    _ = route(&g, [(10, 0, .changed, .none)], start: 4)
    let tick = g.tick(at: 4.05)
    #expect(!tick)
  }

  @Test func theFadeStaysSolidThenStepsDown() {
    var fade = FadeTimer()
    #expect(fade.opacityStep(at: 0) == 0)
    fade.show(at: 1)
    #expect(fade.opacityStep(at: 2.1) == 3)
    #expect(fade.opacityStep(at: 2.25) == 2)
    #expect(fade.opacityStep(at: 2.33) == 1)
    #expect(fade.opacityStep(at: 2.4) == 0)
    // An earlier time does not shorten the showing.
    fade.show(at: 0.5)
    #expect(fade.opacityStep(at: 2.1) == 3)
  }
}
