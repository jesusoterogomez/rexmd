/// A phase of a trackpad gesture: the finger phase (`NSEvent.phase`) or the momentum after it
/// (`NSEvent.momentumPhase`). The viewer reports a cancelled phase as `.ended`.
public enum GesturePhase: Sendable { case none, began, changed, ended }

/// Turns trackpad events, terminal wheel ticks and keys into the page's scroll offset, in device pixels.
///
/// Trackpad events come from a system-wide monitor, so they say how far the fingers moved but not over which pane.
/// The terminal's wheel ticks, one per row, say that a gesture is over this pane. A gesture starts unclaimed: its
/// events are kept and not applied. A tick within 0.15 s of the latest trackpad event claims it: the unclaimed deltas
/// of the last 0.15 s are applied at once (older ones were scrolled with the pointer elsewhere) and later events move
/// the page 1:1. A claimed gesture is released when more than 0.35 s have passed since
/// the latest tick and it has moved more than 4 rows since then (the pointer has left the pane). A tick with no
/// trackpad event in the previous 0.15 s (a plain mouse wheel) moves the page one row through the spring.
///
/// While the fingers of a claimed gesture are down, movement past an edge is shown as `rubberBand(_:dimension:)` of
/// the distance. Momentum never moves the page past an edge. When the fingers lift, or the gesture is released or
/// ends while the page is past an edge, the page springs back to the edge.
///
/// Wheel ticks, keys (`scroll(byPx:)`) and animated jumps move a critically damped spring's target; that movement stays
/// within `0...maxOffset` and never passes its target. The latest input wins: a key or jump during a gesture or a
/// spring-back takes over the page and cancels the stretch, and the next delta of a claimed gesture takes the page
/// back from wherever the spring had brought it.
///
/// Times are in seconds, from any clock that only moves forward; a time earlier than the latest one passed in is
/// taken as the latest one. Non-finite deltas and sizes are ignored. The model reads no clock and is deterministic.
public struct ScrollModel: Sendable {
  /// May lie outside `0...maxOffset` while the page is stretched past an edge (`overscroll` is not 0).
  public private(set) var offset: Double = 0

  /// The largest offset at rest: the page height minus the view height, 0 for a page shorter than the view.
  /// When it falls below the offset, the offset moves to it at once (re-basing a gesture whose fingers are down on
  /// the new bottom), unless an animation is running, which brings the page back; when it grows, nothing moves.
  public var maxOffset: Double {
    get { maxOffsetStorage }
    set { setMaxOffset(newValue) }
  }
  /// The height of the view, which bounds how far the page can be stretched past an edge. A change re-bases a
  /// stretch shown by fingers that are down at the edge.
  public var viewHeight: Double {
    get { viewHeightStorage }
    set { setViewHeight(newValue) }
  }
  /// The height of one terminal row: how far a wheel tick moves the page.
  public var rowHeight: Double {
    get { rowHeightStorage }
    set { rowHeightStorage = Self.sanitizedSize(newValue) ?? rowHeightStorage }
  }

  /// Whether the latest trackpad gesture was claimed for this pane, so its events move the page.
  public private(set) var isGestureClaimed = false
  /// The offset the page is drawn at: `offset` within `0...maxOffset`.
  public var clampedOffset: Double { clamped(offset) }
  /// How far the page is stretched past an edge: negative above the top, positive past the bottom, otherwise 0. The
  /// viewer draws the page shifted by this and leaves the gap empty.
  public var overscroll: Double { offset - clampedOffset }
  /// Whether a spring is moving the page, so `step(to:)` has work to do.
  public var isAnimating: Bool { motion != .idle }

  public init() {}

  /// A precise trackpad event. `deltaPx` is positive when the content moves up (scrolling down the page). With
  /// `overPane`, the caller knows the pointer is over this pane: the event claims its gesture as a tick would (applying
  /// the backlog), and keeps it from being released, so no terminal tick is needed.
  public mutating func nativeScroll(
    deltaPx: Double, phase: GesturePhase, momentum: GesturePhase, overPane: Bool = false, at t: Double
  ) {
    let now = advanceTime(to: t)
    let delta = deltaPx.isFinite ? deltaPx : 0
    if phase != .none {
      if phase == .began {
        isGestureClaimed = false
        unclaimed.removeAll()
        sinceTick = 0
        // Momentum still arriving belongs to the previous gesture until this gesture's fingers lift.
        ignoresMomentum = momentumRunning
        momentumRunning = false
      }
      fingersDown = phase != .ended
      if phase == .ended { ignoresMomentum = false }
    } else if momentum != .none {
      if ignoresMomentum {
        if momentum == .ended { ignoresMomentum = false }
        return
      }
      fingersDown = false
      momentumRunning = momentum != .ended
    } else {
      fingersDown = false
    }
    lastNative = now
    if overPane {
      // Known to be over this pane: claimed as a tick would claim it, and held as though ticks kept arriving.
      lastTick = now
      sinceTick = 0
      if !isGestureClaimed {
        isGestureClaimed = true
        forgetOldUnclaimed(at: now)
        let backlog = unclaimed.reduce(0) { $0 + $1.delta }
        unclaimed.removeAll()
        apply(backlog, stretching: fingersDown)
      }
    }
    if isGestureClaimed {
      sinceTick += abs(delta)
      if now - lastTick > Self.releaseAfter, sinceTick > rowHeight * Self.releaseRows {
        isGestureClaimed = false
      } else {
        apply(delta, stretching: fingersDown)
      }
    } else {
      forgetOldUnclaimed(at: now)
      if delta != 0 { unclaimed.append((now, delta)) }
      if unclaimed.count > Self.maxUnclaimedKept { unclaimed.removeFirst(unclaimed.count - Self.maxUnclaimedKept) }
    }
    springBackIfStranded(at: now)
  }

  /// A wheel tick from the terminal: `direction` is +1 down, -1 up; 0 is ignored.
  public mutating func wheelTick(direction: Int, at t: Double) {
    let now = advanceTime(to: t)
    guard direction != 0 else { return }
    tickTimes.append(now)
    forgetOldTicks(at: now)
    lastTick = now
    sinceTick = 0
    if now - lastNative < Self.claimWindow {
      if !isGestureClaimed {
        isGestureClaimed = true
        forgetOldUnclaimed(at: now)
        let backlog = unclaimed.reduce(0) { $0 + $1.delta }
        unclaimed.removeAll()
        apply(backlog, stretching: fingersDown)
        springBackIfStranded(at: now)
      }
      return
    }
    let base = motion == .spring ? target : clampedOffset
    startSpring(to: base + Double(direction.signum()) * rowHeight, at: now)
  }

  /// Keys: moves the spring's target by `byPx`, animated.
  public mutating func scroll(byPx: Double) {
    guard byPx.isFinite else { return }
    let base = motion == .spring ? target : clampedOffset
    startSpring(to: base + byPx, at: nil)
  }

  /// Moves to `offset`, clamped to `0...maxOffset`: through the spring, or at once, which ends every animation.
  public mutating func jump(to offset: Double, animated: Bool) {
    guard offset.isFinite else { return }
    if animated {
      startSpring(to: offset, at: nil)
    } else {
      self.offset = clamped(offset)
      stopMotion()
    }
  }

  /// Advances animation to time `t`. Returns true while anything is still moving.
  ///
  /// One call simulates at most 1/30 s, so a call after a long idle gap does bounded work.
  public mutating func step(to t: Double) -> Bool {
    let now = advanceTime(to: t)
    forgetOldTicks(at: now)
    guard motion != .idle else {
      clock = now
      return false
    }
    var remaining = min(now - (clock ?? now), Self.maxStepInterval)
    clock = now
    let omega = motion == .springBack ? Self.springBackOmega : tickOmega(at: now)
    while remaining > 0, motion != .idle {
      let h = min(remaining, Self.integrationStep)
      integrate(h, omega: omega)
      remaining -= h
    }
    if motion != .idle, abs(goal - offset) < Self.restDistance, abs(velocity) < Self.restSpeed {
      offset = goal
      stopMotion()
    }
    return motion != .idle
  }

  // MARK: constants the prototype settled on

  private static let claimWindow = 0.15
  private static let releaseAfter = 0.35
  private static let releaseRows = 4.0
  // Shared with `SidewaysMotion`, so a block moves sideways with the page's springs.
  static let rateWindow = 0.12
  static let integrationStep = 0.004
  static let maxStepInterval = 1.0 / 30
  static let restDistance = 0.3
  static let restSpeed = 4.0
  static let springBackOmega = 18.0
  /// The most ticks kept for the rate: 6 ticks in 0.12 s already give the stiffest spring.
  private static let maxTicksKept = 16
  /// The most unclaimed deltas kept: a trackpad sends about 18 in 0.15 s.
  private static let maxUnclaimedKept = 256
  /// Sizes are capped here (well past any page) so the spring's arithmetic stays finite.
  private static let maxSize = 1e15
  /// A stretch shown this close to the view height is treated as this, so the distance behind it stays finite.
  public static let maxStretchFraction = 0.9

  // MARK: state

  private enum Motion { case idle, spring, springBack }

  private var maxOffsetStorage = 0.0
  private var viewHeightStorage = 0.0
  private var rowHeightStorage = 0.0

  private var motion = Motion.idle
  private var target = 0.0
  private var velocity = 0.0
  /// The time the animation has been simulated up to; nil when it starts at the next `step(to:)`.
  private var clock: Double?
  private var latestTime = -Double.infinity
  private var tickTimes: [Double] = []

  /// Deltas of the unclaimed gesture from the last 0.15 s: what a claiming tick applies.
  private var unclaimed: [(time: Double, delta: Double)] = []
  private var lastNative = -Double.infinity
  private var lastTick = -Double.infinity
  /// Distance moved by the claimed gesture since the latest tick.
  private var sinceTick = 0.0
  private var fingersDown = false
  private var momentumRunning = false
  /// Set when a gesture began while the previous one's momentum was still arriving.
  private var ignoresMomentum = false

  // MARK: helpers

  private static func sanitizedSize(_ value: Double) -> Double? {
    value.isFinite ? min(max(value, 0), maxSize) : nil
  }

  private func clamped(_ value: Double) -> Double { min(max(value, 0), maxOffset) }

  private var isOutOfBounds: Bool { offset < 0 || offset > maxOffset }

  /// Where the current animation is heading: the spring's target, or the edge the page is springing back to.
  private var goal: Double {
    switch motion {
    case .spring, .idle: target
    case .springBack: offset < 0 ? 0 : maxOffset
    }
  }

  private mutating func advanceTime(to t: Double) -> Double {
    if t.isFinite {
      latestTime = max(latestTime, t)
    } else if !latestTime.isFinite {
      latestTime = 0
    }
    return latestTime
  }

  private mutating func forgetOldTicks(at now: Double) {
    tickTimes.removeAll { now - $0 >= Self.rateWindow }
    if tickTimes.count > Self.maxTicksKept { tickTimes.removeFirst(tickTimes.count - Self.maxTicksKept) }
  }

  /// Keeps the unclaimed deltas a tick at `now` could claim: those of the last 0.15 s. This departs from the
  /// prototype, which kept one total since `.began`, on purpose: deltas scrolled with the pointer over another pane
  /// (by a gesture released earlier, or by precise events with no phase) are never applied later in one jump.
  private mutating func forgetOldUnclaimed(at now: Double) {
    unclaimed.removeAll { now - $0.time >= Self.claimWindow }
  }

  /// Stiffer while ticks arrive quickly, so a fast wheel keeps up: from 16 up to 46 at 48 ticks per second.
  private func tickOmega(at now: Double) -> Double {
    Self.tickOmega(ticks: tickTimes, at: now)
  }

  /// The wheel spring's stiffness for wheel ticks at `ticks`, at `now`.
  static func tickOmega(ticks: [Double], at now: Double) -> Double {
    let rate = Double(ticks.filter { now - $0 < rateWindow }.count) / rateWindow
    return 16 + 30 * min(max((rate - 8) / 40, 0), 1)
  }

  /// The offset the gesture would have without the rubber band: past an edge, the distance behind the stretch.
  private var unstretchedOffset: Double {
    let cap = viewHeight * Self.maxStretchFraction
    if offset < 0 { return -rubberBandInverse(min(-offset, cap), dimension: viewHeight) }
    if offset > maxOffset { return maxOffset + rubberBandInverse(min(offset - maxOffset, cap), dimension: viewHeight) }
    return offset
  }

  private func stretched(_ position: Double) -> Double {
    if position < 0 { return -rubberBand(-position, dimension: viewHeight) }
    if position > maxOffset { return maxOffset + rubberBand(position - maxOffset, dimension: viewHeight) }
    return position
  }

  /// Moves the page by a claimed gesture's delta, which takes over from any animation. Without `stretching`
  /// (momentum), the page stops at an edge, and a page already past one is left to spring back.
  private mutating func apply(_ delta: Double, stretching: Bool) {
    guard delta != 0 else { return }
    if stretching {
      let position = unstretchedOffset + delta
      guard position.isFinite else { return }
      offset = stretched(position)
    } else {
      guard !isOutOfBounds else { return }
      offset = clamped(offset + delta)
    }
    stopMotion()
  }

  /// Starts the spring back to the edge when the page is past one and nothing else will bring it back.
  private mutating func springBackIfStranded(at now: Double) {
    guard motion == .idle, isOutOfBounds, !(isGestureClaimed && fingersDown) else { return }
    motion = .springBack
    velocity = 0
    clock = now
  }

  /// Sends the spring to `destination`, clamped. Starting from rest, the animation starts at `now`, or at the next
  /// `step(to:)` when the input has no time; a running animation keeps its velocity.
  private mutating func startSpring(to destination: Double, at now: Double?) {
    if motion == .idle {
      velocity = 0
      clock = now
    }
    target = clamped(destination)
    motion = .spring
  }

  private mutating func stopMotion() {
    motion = .idle
    velocity = 0
    target = clampedOffset
  }

  /// One semi-implicit Euler step of a critically damped spring. The page never passes the goal (it rests there if
  /// it would), and the spring never moves it further outside `0...maxOffset` than it already is.
  private mutating func integrate(_ h: Double, omega: Double) {
    let goal = self.goal
    let before = offset
    if motion == .springBack, before >= 0, before <= maxOffset {
      stopMotion()
      return
    }
    velocity += (omega * omega * (goal - before) - 2 * omega * velocity) * h
    var after = before + velocity * h
    if motion == .spring { after = min(max(after, min(0, before)), max(maxOffset, before)) }
    if (before < goal && after >= goal) || (before > goal && after <= goal) {
      offset = goal
      stopMotion()
    } else {
      offset = after
    }
  }

  private mutating func setMaxOffset(_ newValue: Double) {
    guard let newMax = Self.sanitizedSize(newValue), newMax != maxOffsetStorage else { return }
    let grew = newMax > maxOffsetStorage
    maxOffsetStorage = newMax
    target = clamped(target)
    if motion == .springBack, !isOutOfBounds { stopMotion() }
    // Past a bottom that moved up, with nothing animating: move to it at once. With the fingers down this re-bases
    // the gesture on the new bottom, so its stretch starts again from what the fingers move next. A bottom that moved
    // down (layout found more page during a pull) leaves the page where the fingers hold it, its stretch now measured
    // from the new bottom, instead of snapping the stretch away. A stretch above the top is left alone: the top edge
    // has not moved.
    guard !grew, offset > newMax, motion == .idle else { return }
    offset = newMax
    target = clampedOffset
  }

  private mutating func setViewHeight(_ newValue: Double) {
    guard let newHeight = Self.sanitizedSize(newValue), newHeight != viewHeightStorage else { return }
    viewHeightStorage = newHeight
    // A stretch shown by the fingers was measured against the old view: re-base the gesture at the edge, so its
    // stretch starts again from what the fingers move next. A spring-back returns to the edge on its own.
    guard isGestureClaimed, fingersDown, motion == .idle, isOutOfBounds else { return }
    offset = clampedOffset
    target = offset
  }
}
