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

  /// With a display link running frames at full rate, the timer only stands in for it once it has gone quiet; without
  /// one, or at the slower rates, the timer runs every frame.
  @Test func theTimerStandsInForAQuietDisplayLinkOnly() {
    #expect(FramePacing.timerRunsFrame(rate: .frames, lastDisplayFrameAt: nil, at: 100))
    #expect(!FramePacing.timerRunsFrame(rate: .frames, lastDisplayFrameAt: 99.99, at: 100))
    #expect(!FramePacing.timerRunsFrame(rate: .frames, lastDisplayFrameAt: 100 - FramePacing.fallbackSeconds + 0.001, at: 100))
    #expect(FramePacing.timerRunsFrame(rate: .frames, lastDisplayFrameAt: 100 - FramePacing.fallbackSeconds - 0.001, at: 100))
    // A link not yet fired since it was made.
    #expect(FramePacing.timerRunsFrame(rate: .frames, lastDisplayFrameAt: -.infinity, at: 100))
    #expect(FramePacing.timerRunsFrame(rate: .watch, lastDisplayFrameAt: 99.99, at: 100))
    #expect(FramePacing.timerRunsFrame(rate: .rest, lastDisplayFrameAt: 99.99, at: 100))
  }

  /// Frames at full rate come every refresh of the display (8.33 ms at 120 Hz, 16.7 ms at 60 Hz), or every 8 ms by the
  /// timer while no display link runs them or its period is not believable.
  @Test func framesComeEveryRefreshOrEvery8Ms() {
    #expect(FramePacing.frameSeconds(displayPeriod: nil) == 0.008)
    #expect(FramePacing.frameSeconds(displayPeriod: 1.0 / 120) == 1.0 / 120)
    #expect(FramePacing.frameSeconds(displayPeriod: 1.0 / 60) == 1.0 / 60)
    #expect(FramePacing.frameSeconds(displayPeriod: 0) == 0.008)
    #expect(FramePacing.frameSeconds(displayPeriod: 1) == 0.008)
  }

  /// Input at full rate waits for the next refresh's frame, unless the link is half a period late; with the timer, it
  /// runs a frame once a timer period has passed, as before.
  @Test func inputWaitsForTheNextRefreshUnlessTheLinkIsLate() {
    #expect(FramePacing.inputPeriod(displayPeriod: nil) == 0.008)
    let period = FramePacing.inputPeriod(displayPeriod: 1.0 / 120)
    #expect(abs(period - 0.0125) < 1e-9)
    #expect(!framesAfterInput(now: 1.0087, lastFrameAt: 1.0, period: period))
    #expect(framesAfterInput(now: 1.0126, lastFrameAt: 1.0, period: period))
  }

  /// A frame the display link ran is drawn for the time of its refresh, even when the link ran it late; others for
  /// now. Time never goes back past the last frame's, nor ahead of now.
  @Test func aFrameIsDrawnForItsRefresh() {
    #expect(FramePacing.frameTime(refreshedAt: 10.000, now: 10.005, lastFrameAt: 9.99) == 10.000)
    #expect(FramePacing.frameTime(refreshedAt: nil, now: 10.005, lastFrameAt: 9.99) == 10.005)
    // A frame input ran after the refresh: the next refresh's frame does not go back to before it.
    #expect(FramePacing.frameTime(refreshedAt: 10.000, now: 10.005, lastFrameAt: 10.002) == 10.002)
    #expect(FramePacing.frameTime(refreshedAt: 10.010, now: 10.005, lastFrameAt: 9.99) == 10.005)
  }

  /// A check that finds no Rex window keeps the display followed so far; one that finds it on another display moves to
  /// that display.
  @Test func aDisplayCheckWithoutARexWindowKeepsTheDisplay() {
    #expect(FramePacing.display(current: 1, measured: nil) == 1)
    #expect(FramePacing.display(current: 1, measured: 2) == 2)
    #expect(FramePacing.display(current: nil, measured: nil) == nil)
  }
}
