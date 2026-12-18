import RexmdViewer
import Testing

@Suite struct FrameLoopTests {
  /// A painted viewer with nothing to do, no input for a long time, and the pointer elsewhere.
  private func idle() -> LoopDemand {
    var demand = LoopDemand()
    demand.isPainted = true
    return demand
  }

  @Test func anIdleViewerRests() {
    #expect(loopRate(for: idle(), at: 100) == .rest)
  }

  @Test func theRatesRunEvery8MsAFewTimesASecondAndOnceASecond() {
    #expect(LoopRate.frames.interval == 0.008)
    #expect(LoopRate.watch.interval == 0.25)
    #expect(LoopRate.rest.interval == 1.0)
    // Only the slow rates let the system move their wakeups to coalesce them.
    #expect(LoopRate.frames.leeway <= 0.001)
    #expect(LoopRate.watch.leeway > LoopRate.frames.leeway && LoopRate.rest.leeway > LoopRate.watch.leeway)
  }

  @Test func theDisplayScaleIsCheckedLessOftenWhileResting() {
    #expect(LoopRate.frames.scaleCheckSeconds == 1)
    #expect(LoopRate.watch.scaleCheckSeconds == 1)
    #expect(LoopRate.rest.scaleCheckSeconds == 5)
  }

  @Test func somethingMovingOrWorkLeftRunsFrames() {
    var moving = idle()
    moving.isMoving = true
    #expect(loopRate(for: moving, at: 100) == .frames)
    var working = idle()
    working.hasWork = true
    #expect(loopRate(for: working, at: 100) == .frames)
  }

  @Test func inputRunsFramesForAShortTimeAfter() {
    var demand = idle()
    demand.lastInputAt = 100
    #expect(loopRate(for: demand, at: 100) == .frames)
    #expect(loopRate(for: demand, at: 100 + LoopRate.afterInputSeconds - 0.001) == .frames)
    #expect(loopRate(for: demand, at: 100 + LoopRate.afterInputSeconds) == .rest)
  }

  @Test func framesAskedForRunUntilTheirTime() {
    var demand = idle()
    demand.framesUntil = 101.5
    #expect(loopRate(for: demand, at: 101.4) == .frames)
    #expect(loopRate(for: demand, at: 101.5) == .rest)
  }

  /// The pointer over the pane is watched a few times a second, for leaving the pane (which the terminal does not report)
  /// and for the swipe guard's lease, once input and animation are over.
  @Test func thePointerOverThePaneIsWatched() {
    var demand = idle()
    demand.pointerOverPane = true
    #expect(loopRate(for: demand, at: 100) == .watch)
    demand.lastInputAt = 99.9
    #expect(loopRate(for: demand, at: 100) == .frames)
  }

  /// A hint that lights up while Cmd is held is shown, and nothing reports Cmd's changes: Cmd is read every frame.
  @Test func aCmdHintWithNoReportOfCmdRunsFrames() {
    var demand = idle()
    demand.pointerOverPane = true
    demand.watchesCommandKey = true
    #expect(loopRate(for: demand, at: 100) == .frames)
  }

  /// Before the first paint every frame counts, so the paint comes as soon as the size holds; but a pane that Rex has
  /// not sized for a while (its window not on screen) waits for the size's signal, only looking now and then.
  @Test func beforeTheFirstPaintFramesRunUnlessThePaneLongHasNoSize() {
    var demand = LoopDemand()
    #expect(loopRate(for: demand, at: 0) == .frames)
    demand.awaitsPaneSizeSince = 10
    #expect(loopRate(for: demand, at: 10 + LoopRate.startupPatienceSeconds - 0.001) == .frames)
    #expect(loopRate(for: demand, at: 10 + LoopRate.startupPatienceSeconds) == .watch)
    // Input while waiting still runs frames.
    demand.lastInputAt = 12.4
    #expect(loopRate(for: demand, at: 12.5) == .frames)
  }
}
