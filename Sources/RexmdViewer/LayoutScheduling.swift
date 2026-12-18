import CoreGraphics
import RexmdLayout
import RexmdRender
import RexmdScroll

/// A page laid out a step at a time from the top, as `Page` is. The only way the scheduler lays it out is a
/// budgeted step.
@MainActor public protocol ProgressiveLayout: AnyObject {
  /// The page's height: exact once `isLayoutComplete`, an estimate before.
  var heightPx: Int { get }
  /// Positions above this are laid out.
  var laidOutHeightPx: CGFloat { get }
  var isLayoutComplete: Bool { get }
  @discardableResult func continueLayout(budget: Duration) -> Bool
}

extension Page: ProgressiveLayout {}

/// Keeps layout work from taking over the main thread when layout steps are slow.
///
/// Layout runs at most once per frame. After layout that took `d` seconds, the next waits `costMultiple × d` after it
/// ended, so it takes at most `1 / (1 + costMultiple)` of the time: a quarter for idle layout (multiple 3), two
/// thirds while the reader waits for it (multiple 0.5).
public struct LayoutPacer: Sendable {
  /// How much earlier than a frame period after the last the next frame may come.
  public static let frameJitter = 0.001
  private var nextAllowed = -Double.infinity

  public init() {}

  public func mayRun(at t: Double) -> Bool { t >= nextAllowed }

  /// Layout ran in the frame at `frameTime`, ended at `endedAt` and took `duration` seconds; frames come every
  /// `frameSeconds` (`FramePacing.frameSeconds`).
  public mutating func ran(
    frameTime: Double, endedAt: Double, took duration: Double, costMultiple: Double,
    frameSeconds: Double = LoopRate.frames.interval
  ) {
    nextAllowed = max(frameTime + frameSeconds - Self.frameJitter, endedAt + costMultiple * max(0, duration))
  }
}

/// `G` and End: keeps the page heading for its end while the end moves as layout proceeds.
///
/// `step` returns the end to animate to whenever it differs from the one last returned. Following stops when the
/// page is laid out whole and the view rests at the end, or on `cancel` (any other scroll input).
public struct EndFollower: Sendable {
  public private(set) var isFollowing = false
  private var target: Double?
  private var startedAt = 0.0
  /// Seconds from the latest `start` to the view resting at the true end; nil until a follow completes.
  public private(set) var lastDuration: Double?

  public init() {}

  public mutating func start(at t: Double) {
    isFollowing = true
    target = nil
    startedAt = t
  }

  public mutating func cancel() {
    isFollowing = false
    target = nil
  }

  /// One frame. Returns where to animate to when the end moved, nil otherwise.
  public mutating func step(maxOffset: Double, offset: Double, isAnimating: Bool, layoutComplete: Bool, at t: Double)
    -> Double?
  {
    guard isFollowing else { return nil }
    if target != maxOffset {
      target = maxOffset
      return maxOffset
    }
    if layoutComplete, !isAnimating, abs(offset - maxOffset) < 0.5 {
      lastDuration = t - startedAt
      cancel()
    }
    return nil
  }
}

/// Decides each frame's layout work: none, one idle step (a quarter of the time at most) or, while the reader waits for
/// layout (following the end, or a visible tile is below the laid-out part), steps on the shown page for about 6 ms
/// (two thirds of the time at most: the screen is waiting on layout then, and steps are short, so input still answers
/// within a frame). Every step has the 1.5 ms budget `Page.continueLayout` is tuned for. Input and animation frames get
/// no idle step. Those times are for frames 8 ms apart; frames further apart (paced to a 60 Hz display) get layout in
/// proportion (`frameShare`), so a page is laid out as fast at any refresh rate.
@MainActor public struct LayoutScheduler {
  public static let stepBudget = Duration.microseconds(1_500)
  /// While the reader waits, steps start until this much of the frame has gone to layout, less one step's budget.
  public static let urgentSeconds = 0.006

  static let stepSeconds = 0.0015

  /// The layout a frame `frameSeconds` after the last gets, as a multiple of what a frame of the timer's 8 ms gets.
  public static func frameShare(frameSeconds: Double) -> Double {
    min(max(frameSeconds / LoopRate.frames.interval, 0.5), 3)
  }

  public var follower = EndFollower()
  private var pacer = LayoutPacer()
  private let clock: () -> Double

  /// `clock` measures each step, in seconds.
  public init(clock: @escaping () -> Double) {
    self.clock = clock
  }

  /// One frame at `t`, `frameSeconds` after the last at full rate: lays out `page` (or, when it is done and the frame is
  /// idle, `other`) if a step is due, sets the scroll model's `maxOffset` from the page's height, and moves the
  /// animation's target when following the end. Returns whether a step ran.
  @discardableResult public mutating func frame(
    page: any ProgressiveLayout, other: (any ProgressiveLayout)?, scroll: inout ScrollModel, viewHeightPx: Int,
    needsCatchUp: Bool, isIdle: Bool, frameSeconds: Double = LoopRate.frames.interval, at t: Double
  ) -> Bool {
    let urgent = follower.isFollowing || needsCatchUp
    var target: (any ProgressiveLayout)?
    if !page.isLayoutComplete {
      if urgent || isIdle { target = page }
    } else if isIdle, !urgent, let other, !other.isLayoutComplete {
      target = other
    }
    var ran = false
    if let target, pacer.mayRun(at: t) {
      // Idle, one step per 8 ms of frame; while the reader waits, steps start until 4.5 ms per 8 ms of frame have gone.
      let share = Self.frameShare(frameSeconds: frameSeconds)
      let idleSteps = max(1, Int(share.rounded()))
      let urgentStartsUntil = (Self.urgentSeconds - Self.stepSeconds) * share
      let before = clock()
      var after = before
      var steps = 0
      repeat {
        target.continueLayout(budget: Self.stepBudget)
        after = clock()
        steps += 1
      } while !target.isLayoutComplete && (urgent ? after - before < urgentStartsUntil : steps < idleSteps)
      pacer.ran(
        frameTime: t, endedAt: after, took: after - before, costMultiple: urgent ? 0.5 : 3, frameSeconds: frameSeconds)
      ran = true
    }
    scroll.maxOffset = Double(max(0, page.heightPx - viewHeightPx))
    if let end = follower.step(
      maxOffset: scroll.maxOffset, offset: scroll.clampedOffset, isAnimating: scroll.isAnimating,
      layoutComplete: page.isLayoutComplete, at: t)
    {
      scroll.jump(to: end, animated: true)
    }
    return ran
  }
}

/// Lays `page` out in budgeted steps until `isDone` holds, the page is complete, or `seconds` have passed, whichever
/// comes first; at most one step overruns the time. Returns `isDone()`.
@MainActor @discardableResult public func layOut(
  _ page: any ProgressiveLayout, until isDone: () -> Bool, forAtMost seconds: Double, clock: () -> Double
) -> Bool {
  let start = clock()
  while !isDone(), !page.isLayoutComplete, clock() - start < seconds {
    page.continueLayout(budget: LayoutScheduler.stepBudget)
  }
  return isDone()
}

/// Whether tile `index` can be drawn now. Drawing lays the page out synchronously through the tile's bottom, so a tile
/// more than `allowancePx` below the laid-out part waits for budgeted layout to reach it instead of stalling the frame.
public func canDrawTile(
  index: Int, laidOutHeightPx: CGFloat, isLayoutComplete: Bool, tileHeightPx: Int = TileRasterizer.tileHeightPx,
  allowancePx: CGFloat = 1_024
) -> Bool {
  isLayoutComplete || CGFloat(index + 1) * CGFloat(tileHeightPx) <= laidOutHeightPx + allowancePx
}
