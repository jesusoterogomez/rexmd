import CoreGraphics
import RexmdScroll
import RexmdSetup
@testable import RexmdViewer
import Testing

/// Where the pause applies: over diagrams, code blocks that scroll sideways and the diagram viewer, with a grace and a
/// gesture's hold.
@Suite struct SwipeScopeTests {
  let diagram = CGRect(x: 100, y: 1000, width: 800, height: 400)
  let code = CGRect(x: 100, y: 1500, width: 800, height: 200)
  let margin = 15.0

  func wanted(
    _ pointer: CGPoint?, viewerOpen: Bool = false, holding: Bool = false, sinceLeaving: Double = .infinity
  ) -> Bool {
    swipePauseWanted(
      pointer: pointer, targets: [diagram, code], marginPx: margin, viewerOpen: viewerOpen, holding: holding,
      sinceLeaving: sinceLeaving)
  }

  @Test func thePauseIsWantedOnlyOverATargetOrNearItsEdge() {
    #expect(wanted(CGPoint(x: 500, y: 1200)))
    #expect(wanted(CGPoint(x: 500, y: 1600)))
    // Within the margin, so the switch is under way before the pointer reaches the block.
    #expect(wanted(CGPoint(x: 500, y: 1000 - 14)))
    #expect(wanted(CGPoint(x: 100 - 14, y: 1200)))
    // Text above, the gap between the blocks, and off the page.
    #expect(!wanted(CGPoint(x: 500, y: 1000 - 16)))
    #expect(!wanted(CGPoint(x: 500, y: 1450)))
    #expect(!wanted(CGPoint(x: 950, y: 1200)))
    #expect(!wanted(nil))
  }

  @Test func theDiagramViewerAGestureHoldAndTheGraceKeepThePause() {
    #expect(wanted(nil, viewerOpen: true))
    #expect(wanted(CGPoint(x: 500, y: 0), viewerOpen: true))
    #expect(wanted(CGPoint(x: 500, y: 0), holding: true))
    #expect(wanted(CGPoint(x: 500, y: 0), sinceLeaving: SwipeScopeTiming.graceSeconds - 0.01))
    #expect(!wanted(CGPoint(x: 500, y: 0), sinceLeaving: SwipeScopeTiming.graceSeconds))
    #expect(SwipeScopeTiming.graceSeconds >= 0.3 && SwipeScopeTiming.graceSeconds <= 0.5)
  }

  /// One frame of `scope` with the pointer in the pane at `pointer`.
  func step(
    _ scope: inout SwipeScope, _ pointer: CGPoint?, inPane: Bool = true, viewerOpen: Bool = false,
    grabbing: Bool = false, at t: Double
  ) -> Bool {
    scope.wanted(
      inPane: inPane, pointer: pointer, targets: [diagram, code], marginPx: margin, viewerOpen: viewerOpen,
      blockMoving: grabbing, at: t)
  }

  let onDiagram = CGPoint(x: 500, y: 1200), inGap = CGPoint(x: 500, y: 1450), onCode = CGPoint(x: 500, y: 1600)
  let onText = CGPoint(x: 500, y: 200)

  @Test func movingBetweenNeighbouringTargetsKeepsThePauseThroughTheGap() {
    var scope = SwipeScope()
    #expect(step(&scope, onDiagram, at: 0))
    #expect(step(&scope, inGap, at: 0.1))
    #expect(step(&scope, inGap, at: 0.3))
    #expect(step(&scope, onCode, at: 0.35))
    #expect(step(&scope, onText, at: 0.5))
    #expect(step(&scope, onText, at: 0.74))
    #expect(!step(&scope, onText, at: 0.76))
  }

  @Test func leavingThePaneEndsThePauseAtOnceAndComingBackOverTextDoesNotStartIt() {
    var scope = SwipeScope()
    #expect(step(&scope, onDiagram, at: 0))
    #expect(!step(&scope, onDiagram, inPane: false, at: 0.05))
    #expect(!step(&scope, onText, at: 0.1))
  }

  @Test func theDiagramViewerPausesAnywhereInThePane() {
    var scope = SwipeScope()
    #expect(step(&scope, nil, viewerOpen: true, at: 0))
    #expect(step(&scope, onText, viewerOpen: true, at: 1))
    #expect(!step(&scope, onText, inPane: false, viewerOpen: true, at: 2))
  }

  @Test func aGrabDragCountsAsOverATarget() {
    var scope = SwipeScope()
    #expect(step(&scope, onDiagram, at: 0))
    #expect(step(&scope, onText, grabbing: true, at: 2))
    #expect(step(&scope, onText, at: 2.3))
    #expect(!step(&scope, onText, at: 2.5))
  }

  @Test func aGestureThatStartedOverATargetHoldsThePauseUntilItsMomentumEnds() {
    var scope = SwipeScope()
    #expect(step(&scope, onDiagram, at: 0))
    scope.gesture.note(phase: .began, momentum: .none, paused: true, at: 0.1)
    // The page scrolls the diagram out from under the still pointer.
    for t in stride(from: 0.2, through: 1.0, by: 0.1) {
      scope.gesture.note(phase: .changed, momentum: .none, paused: true, at: t)
      #expect(step(&scope, onText, at: t))
    }
    scope.gesture.note(phase: .ended, momentum: .none, paused: true, at: 1.05)
    scope.gesture.note(phase: .none, momentum: .began, paused: true, at: 1.1)
    for t in stride(from: 1.2, through: 2.0, by: 0.1) {
      scope.gesture.note(phase: .none, momentum: .changed, paused: true, at: t)
      #expect(step(&scope, onText, at: t))
    }
    scope.gesture.note(phase: .none, momentum: .ended, paused: true, at: 2.1)
    // The grace counts from the last frame the gesture held the pause.
    #expect(!scope.gesture.isHolding(at: 2.1))
    #expect(step(&scope, onText, at: 2.3))
    #expect(!step(&scope, onText, at: 2.5))
  }

  /// A block that bounces at an end, or springs back from a stretch, after its gesture's momentum ended (or its fingers
  /// lifted with no momentum) is still that gesture: the pause holds until it rests, then the grace runs.
  @Test func aBlockStillBouncingAfterItsGestureEndedHoldsThePause() {
    var scope = SwipeScope()
    #expect(step(&scope, onCode, at: 0))
    scope.gesture.note(phase: .began, momentum: .none, paused: true, at: 0.1)
    scope.gesture.note(phase: .ended, momentum: .none, paused: true, at: 0.2)
    scope.gesture.note(phase: .none, momentum: .began, paused: true, at: 0.25)
    scope.gesture.note(phase: .none, momentum: .ended, paused: true, at: 0.3)
    #expect(!scope.gesture.isHolding(at: 0.3))
    // The page moved the block from under the pointer meanwhile; the block bounces on until 1.0.
    for t in stride(from: 0.4, through: 1.0, by: 0.1) { #expect(step(&scope, onText, grabbing: true, at: t)) }
    #expect(step(&scope, onText, at: 1.3))
    #expect(!step(&scope, onText, at: 1.5))
  }

  @Test func aGestureThatStartedOffTargetsHoldsNothing() {
    var scope = SwipeScope()
    #expect(!step(&scope, onText, at: 0))
    scope.gesture.note(phase: .began, momentum: .none, paused: false, at: 0.1)
    scope.gesture.note(phase: .changed, momentum: .none, paused: false, at: 0.2)
    #expect(!step(&scope, onText, at: 0.2))
    // Scrolled onto a diagram, then off it: the pause follows the targets.
    #expect(step(&scope, onDiagram, at: 0.3))
    scope.gesture.note(phase: .changed, momentum: .none, paused: true, at: 0.4)
    #expect(step(&scope, onText, at: 0.5))
    #expect(!step(&scope, onText, at: 0.8))
  }

  @Test func aGestureLiftedWithoutMomentumOrWithItsEndLostLetsGo() {
    var lifted = SwipeGestureHold()
    lifted.note(phase: .began, momentum: .none, paused: true, at: 0)
    lifted.note(phase: .ended, momentum: .none, paused: true, at: 1)
    #expect(lifted.isHolding(at: 1.1))
    #expect(!lifted.isHolding(at: 1.01 + SwipeScopeTiming.liftSeconds))
    var lost = SwipeGestureHold()
    lost.note(phase: .began, momentum: .none, paused: true, at: 0)
    lost.note(phase: .changed, momentum: .none, paused: true, at: 1)
    #expect(lost.isHolding(at: 2))
    #expect(!lost.isHolding(at: 1.01 + SwipeScopeTiming.staleSeconds))
  }

  @Test func thePointerIsPlacedInThePaneFromTheLatestReport() {
    // Reported at pane pixel (100, 40) with the system pointer at (500, 800) on screen, at scale 2.
    let place = panePosition(
      at: CGPoint(x: 510, y: 790), reportedScreen: CGPoint(x: 500, y: 800), reportedPane: (100, 40), scale: 2)
    #expect(place?.x == 120 && place?.y == 60)
    #expect(panePosition(at: .zero, reportedScreen: nil, reportedPane: (1, 1), scale: 2) == nil)
  }
}

@Suite struct SwipeGuardRequestTests {
  @Test func theGuardIsAskedOnlyWhenThePointerCameOrWent() {
    #expect(swipeGuardRequest(wanted: false, requested: nil, requestedAt: 0, now: 5) == nil)
    #expect(swipeGuardRequest(wanted: true, requested: nil, requestedAt: 0, now: 5) == true)
    #expect(swipeGuardRequest(wanted: true, requested: false, requestedAt: 4.9, now: 5) == true)
    #expect(swipeGuardRequest(wanted: false, requested: true, requestedAt: 4.9, now: 5) == false)
    #expect(swipeGuardRequest(wanted: false, requested: false, requestedAt: 0, now: 5) == nil)
  }

  @Test func aPointerThatStaysRenewsTheLeaseOnceASecond() {
    let renew = SwipeGuardTiming.renewSeconds
    #expect(swipeGuardRequest(wanted: true, requested: true, requestedAt: 10, now: 10 + renew / 2) == nil)
    #expect(swipeGuardRequest(wanted: true, requested: true, requestedAt: 10, now: 10 + renew) == true)
    // The renewal comes well before the lease runs out.
    #expect(renew * 2 < SwipeGuardTiming.leaseSeconds)
  }

  @Test func aRestoreDeferredForADetachedWindowIsTriedAgainByThisPane() {
    let mine = SwipeGuardRecord(original: "swipe", owner: 100, renewedAt: 0)
    let restore = SwipeGuardStep(change: .restore, file: .delete)
    let deferred = SwipeGuardResult(before: mine, step: restore, applied: false, after: mine, deferred: true)
    #expect(swipeGuardRetriesLeave(inside: false, result: deferred, pid: 100))
    // Not for a pause (skipped, nothing to do), one that went through or failed, or a pause another pane now holds.
    #expect(!swipeGuardRetriesLeave(inside: true, result: deferred, pid: 100))
    var made = deferred
    made.deferred = false
    made.applied = true
    #expect(!swipeGuardRetriesLeave(inside: false, result: made, pid: 100))
    #expect(!swipeGuardRetriesLeave(inside: false, result: deferred, pid: 200))
    #expect(SwipeGuardTiming.detachedRetrySeconds <= 1)
  }

  @Test func aDeferredRecoveryHasTheWatchdogWait() {
    let left = SwipeGuardRecord(original: "swipe", owner: 200, renewedAt: 0)
    let restore = SwipeGuardStep(change: .restore, file: .delete)
    let deferred = SwipeGuardResult(before: left, step: restore, applied: false, after: left, deferred: true)
    #expect(swipeGuardRecoveryNeedsWatchdog(deferred))
    var failed = deferred
    failed.deferred = false
    #expect(!swipeGuardRecoveryNeedsWatchdog(failed))
  }

  @Test func rexIsKnownByItsBundleID() {
    #expect(isRexApp(bundleID: "com.superlogical.rex"))
    #expect(isRexApp(bundleID: "com.superlogical.rex.beta"))
    #expect(!isRexApp(bundleID: "com.superlogical.rexmd-handler"))
    #expect(!isRexApp(bundleID: "com.apple.finder"))
    // An app with no bundle id is not taken to be another app.
    #expect(isRexApp(bundleID: nil))
  }
}
