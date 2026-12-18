import RexmdScroll
@testable import RexmdViewer
import Testing

/// When the system-wide scroll monitor listens: with Rex in front, with the pointer over the pane, and until a gesture
/// it heard has ended, so other apps' scrolling never wakes the viewer.
@Suite struct ScrollMonitorScopeTests {
  @Test func itListensWithRexInFrontOrThePointerOverThePane() {
    let scope = ScrollMonitorScope()
    #expect(scope.wanted(rexIsFrontmost: true, pointerOverPane: false, at: 0))
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: true, at: 0))
    #expect(scope.wanted(rexIsFrontmost: true, pointerOverPane: true, at: 0))
    #expect(!scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 0))
  }

  @Test func aGestureUnderWayKeepsItListeningUntilItsMomentumEnds() {
    var scope = ScrollMonitorScope()
    scope.note(phase: .began, momentum: .none, at: 0)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 0.01))
    scope.note(phase: .changed, momentum: .none, at: 0.5)
    // Fingers resting on the trackpad send nothing for a while: the gesture is still under way.
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 10))
    scope.note(phase: .ended, momentum: .none, at: 11)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 11.05))
    scope.note(phase: .none, momentum: .began, at: 11.02)
    scope.note(phase: .none, momentum: .changed, at: 12)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 13))
    scope.note(phase: .none, momentum: .ended, at: 13)
    #expect(!scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 13))
  }

  @Test func fingersThatLiftWithNoMomentumKeepItOnlyForTheLift() {
    var scope = ScrollMonitorScope()
    scope.note(phase: .began, momentum: .none, at: 0)
    scope.note(phase: .ended, momentum: .none, at: 1)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 1 + ScrollMonitorTiming.liftSeconds - 0.01))
    #expect(!scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 1 + ScrollMonitorTiming.liftSeconds))
    // Momentum usually follows within a frame or two.
    #expect(ScrollMonitorTiming.liftSeconds >= 0.1 && ScrollMonitorTiming.liftSeconds <= 0.5)
  }

  @Test func aGestureWhoseStartWasMissedCountsFromItsNextEvent() {
    var scope = ScrollMonitorScope()
    scope.note(phase: .changed, momentum: .none, at: 0)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 5))
    var momentum = ScrollMonitorScope()
    momentum.note(phase: .none, momentum: .changed, at: 0)
    #expect(momentum.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 5))
  }

  @Test func aNewGestureForgetsTheLiftOfThePreviousOne() {
    var scope = ScrollMonitorScope()
    scope.note(phase: .began, momentum: .none, at: 0)
    scope.note(phase: .ended, momentum: .none, at: 1)
    scope.note(phase: .began, momentum: .none, at: 1.05)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 3))
  }

  @Test func eventsWithNoPhaseChangeNothing() {
    // A precise device that gives no phases: nothing says when it ends, so it holds nothing.
    var scope = ScrollMonitorScope()
    scope.note(phase: .none, momentum: .none, at: 0)
    #expect(!scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 0))
    scope.note(phase: .began, momentum: .none, at: 1)
    scope.note(phase: .none, momentum: .none, at: 2)
    #expect(scope.wanted(rexIsFrontmost: false, pointerOverPane: false, at: 3))
  }
}
