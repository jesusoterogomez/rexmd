import CoreGraphics
import RexmdScroll
import RexmdViewer
import Testing

/// A clock the fake page advances by the time its steps take.
@MainActor private final class FakeClock {
  var now = 0.0
}

/// A page laid out in big batches: each step adds `batchPx` to the laid-out part and costs `stepCost` seconds, and the
/// height beyond it is an estimate that is `estimateError` short until the page is complete.
@MainActor private final class FakePage: ProgressiveLayout {
  let clock: FakeClock
  let finalHeight: Int, batchPx: Int, stepCost: Double, estimateError: Int
  var laid = 2_000
  var budgets: [Duration] = []

  init(clock: FakeClock, finalHeight: Int, batchPx: Int, stepCost: Double, estimateError: Int = 5_000) {
    self.clock = clock
    self.finalHeight = finalHeight
    self.batchPx = batchPx
    self.stepCost = stepCost
    self.estimateError = estimateError
  }

  var heightPx: Int { isLayoutComplete ? finalHeight : finalHeight - estimateError }
  var laidOutHeightPx: CGFloat { CGFloat(min(laid, finalHeight)) }
  var isLayoutComplete: Bool { laid >= finalHeight }

  func continueLayout(budget: Duration) -> Bool {
    budgets.append(budget)
    clock.now += stepCost
    laid = min(finalHeight, laid + batchPx)
    return isLayoutComplete
  }
}

@MainActor @Suite struct LayoutSchedulingTests {
  /// Runs frames every `frame` seconds, 8 ms by default (later when a step overran), until `until` is true or `limit`
  /// seconds pass. Returns the time.
  private func run(
    _ scheduler: inout LayoutScheduler, page: FakePage, scroll: inout ScrollModel, from start: Double, limit: Double,
    idle: Bool = false, frame: Double = 0.008, until: (LayoutScheduler, ScrollModel) -> Bool
  ) -> Double {
    var t = start
    while t < start + limit {
      t = max(t + frame, page.clock.now)
      page.clock.now = t
      scheduler.frame(
        page: page, other: nil, scroll: &scroll, viewHeightPx: 1_000, needsCatchUp: false, isIdle: idle,
        frameSeconds: frame, at: t)
      _ = scroll.step(to: t)
      if until(scheduler, scroll) { break }
    }
    return t
  }

  @Test func endFollowLandsOnTheTrueEndOfAGrowingPage() {
    let clock = FakeClock()
    let page = FakePage(clock: clock, finalHeight: 200_000, batchPx: 20_000, stepCost: 0.002)
    var scheduler = LayoutScheduler(clock: { clock.now })
    var scroll = ScrollModel()
    scroll.viewHeight = 1_000
    scroll.rowHeight = 30
    scheduler.follower.start(at: 0)
    _ = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 10) { s, _ in !s.follower.isFollowing }
    #expect(page.isLayoutComplete)
    #expect(!scheduler.follower.isFollowing)
    #expect(scroll.offset == Double(200_000 - 1_000))
    #expect(scroll.maxOffset == Double(200_000 - 1_000))
    #expect(scheduler.follower.lastDuration != nil)
    // Every layout step had the step budget.
    #expect(!page.budgets.isEmpty && page.budgets.allSatisfy { $0 == LayoutScheduler.stepBudget })
  }

  @Test func scrollInputCancelsTheFollow() {
    let clock = FakeClock()
    let page = FakePage(clock: clock, finalHeight: 200_000, batchPx: 20_000, stepCost: 0.002)
    var scheduler = LayoutScheduler(clock: { clock.now })
    var scroll = ScrollModel()
    scroll.viewHeight = 1_000
    scroll.rowHeight = 30
    scheduler.follower.start(at: 0)
    var t = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 0.05) { _, _ in false }
    #expect(scheduler.follower.isFollowing)
    // A key press: the follow ends and the page goes where the key sends it.
    scheduler.follower.cancel()
    scroll.jump(to: 500, animated: false)
    t = run(&scheduler, page: page, scroll: &scroll, from: t, limit: 5) { _, _ in false }
    #expect(!scheduler.follower.isFollowing)
    #expect(scroll.offset == 500)
    #expect(scheduler.follower.lastDuration == nil)
  }

  @Test func idleLayoutTakesAQuarterOfTheTimeWhenStepsOverrun() {
    let clock = FakeClock()
    // Each step takes 30 ms against a 1.5 ms budget.
    let page = FakePage(clock: clock, finalHeight: 10_000_000, batchPx: 1_000, stepCost: 0.030)
    var scheduler = LayoutScheduler(clock: { clock.now })
    var scroll = ScrollModel()
    scroll.viewHeight = 1_000
    _ = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 3, idle: true) { _, _ in false }
    let busy = Double(page.budgets.count) * 0.030
    #expect(busy <= 0.25 * 3 + 0.030)
    #expect(page.budgets.allSatisfy { $0 == LayoutScheduler.stepBudget })
  }

  @Test func waitingForLayoutTakesAtMostTwoThirdsOfTheTime() {
    let clock = FakeClock()
    // 1 ms steps: about 5 a frame while following, then the pacer waits half as long.
    let page = FakePage(clock: clock, finalHeight: 100_000_000, batchPx: 1_000, stepCost: 0.001)
    var scheduler = LayoutScheduler(clock: { clock.now })
    var scroll = ScrollModel()
    scroll.viewHeight = 1_000
    scheduler.follower.start(at: 0)
    _ = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 2) { _, _ in false }
    let busy = Double(page.budgets.count) * 0.001
    #expect(busy > 0.5 * 2 && busy <= 2.0 / 3 * 2 + 0.006)
  }

  /// Frames paced to a 60 Hz display come half as often as the timer's: each gets twice the layout, so a page is laid
  /// out as fast, idle or while the reader waits, and still within the same share of the time.
  @Test func layoutGoesAsFastPerSecondAtAnyFrameRate() {
    func steps(frame: Double, idle: Bool, stepCost: Double) -> Int {
      let clock = FakeClock()
      let page = FakePage(clock: clock, finalHeight: 100_000_000, batchPx: 1_000, stepCost: stepCost)
      var scheduler = LayoutScheduler(clock: { clock.now })
      var scroll = ScrollModel()
      scroll.viewHeight = 1_000
      if !idle { scheduler.follower.start(at: 0) }
      _ = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 2, idle: idle, frame: frame) { _, _ in false }
      return page.budgets.count
    }
    for (idle, cost) in [(true, 0.0005), (true, 0.001), (false, 0.001)] {
      let timer = Double(steps(frame: 0.008, idle: idle, stepCost: cost))
      let display60 = Double(steps(frame: 1.0 / 60, idle: idle, stepCost: cost))
      let display120 = Double(steps(frame: 1.0 / 120, idle: idle, stepCost: cost))
      #expect(display60 > 0.85 * timer && display60 < 1.15 * timer, "idle \(idle), step \(cost): \(display60) vs \(timer)")
      #expect(display120 > 0.85 * timer && display120 < 1.15 * timer, "idle \(idle), step \(cost): \(display120) vs \(timer)")
      // The share of the time stays within the scheduler's: a quarter idle, two thirds while the reader waits.
      #expect(display60 * cost <= (idle ? 0.25 : 2.0 / 3) * 2 + 0.02)
    }
  }

  @Test func noIdleLayoutWhileFramesAreBusy() {
    let clock = FakeClock()
    let page = FakePage(clock: clock, finalHeight: 100_000, batchPx: 1_000, stepCost: 0.001)
    var scheduler = LayoutScheduler(clock: { clock.now })
    var scroll = ScrollModel()
    _ = run(&scheduler, page: page, scroll: &scroll, from: 0, limit: 0.5, idle: false) { _, _ in false }
    #expect(page.budgets.isEmpty)
  }

  @Test func pacerBacksOffAfterSlowSteps() {
    var pacer = LayoutPacer()
    #expect(pacer.mayRun(at: 0))
    // A 1 ms step: the next frame may run again.
    pacer.ran(frameTime: 0, endedAt: 0.001, took: 0.001, costMultiple: 3)
    #expect(!pacer.mayRun(at: 0.006) && pacer.mayRun(at: 0.008))
    // A 40 ms step ending at 0.05: nothing before 0.05 + 3 × 0.04.
    pacer.ran(frameTime: 0.01, endedAt: 0.05, took: 0.04, costMultiple: 3)
    #expect(!pacer.mayRun(at: 0.169) && pacer.mayRun(at: 0.17))
    // Two thirds of the time while the reader waits.
    pacer.ran(frameTime: 0.2, endedAt: 0.24, took: 0.04, costMultiple: 0.5)
    #expect(!pacer.mayRun(at: 0.259) && pacer.mayRun(at: 0.26))
    // Frames 16.7 ms apart: a short step lets the next one run, which may come a little early.
    pacer.ran(frameTime: 1, endedAt: 1.001, took: 0.001, costMultiple: 3, frameSeconds: 1.0 / 60)
    #expect(!pacer.mayRun(at: 1.008) && pacer.mayRun(at: 1.0157))
  }

  @Test func synchronousLayoutStopsWhenDoneOrOutOfTime() {
    let clock = FakeClock()
    let page = FakePage(clock: clock, finalHeight: 1_000_000, batchPx: 1_000, stepCost: 0.001)
    // Done after the page reaches 5,000 px: 3 steps from 2,000.
    #expect(layOut(page, until: { page.laidOutHeightPx >= 5_000 }, forAtMost: 0.016, clock: { clock.now }))
    #expect(page.budgets.count == 3 && page.budgets.allSatisfy { $0 == LayoutScheduler.stepBudget })
    // Out of time: 10 ms steps against 16 ms give two steps, and it reports not done.
    let slow = FakePage(clock: clock, finalHeight: 1_000_000, batchPx: 1_000, stepCost: 0.010)
    #expect(!layOut(slow, until: { false }, forAtMost: 0.016, clock: { clock.now }))
    #expect(slow.budgets.count == 2)
  }

  @Test func tilesFarBelowTheLaidOutPartWait() {
    // Tile 3 ends at 2048: drawable with 1024 laid out plus the 1024 px allowance, tile 4 is not.
    #expect(canDrawTile(index: 3, laidOutHeightPx: 1_024, isLayoutComplete: false))
    #expect(!canDrawTile(index: 4, laidOutHeightPx: 1_024, isLayoutComplete: false))
    #expect(canDrawTile(index: 400, laidOutHeightPx: 1_024, isLayoutComplete: true))
  }
}
