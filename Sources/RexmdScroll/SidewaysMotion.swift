import Foundation

/// A wide block's sideways place while something moves it: the trackpad, the wheel or a mouse drag, with the page's own
/// rubber band and springs.
///
/// The block scrolls `0...rangePx`. Past either end it stretches: `offset` stays at the end and `stretch` says how far
/// the block shows past it (negative before the start, positive past the end), which the viewer shows by placing the
/// block's sliding picture further along, over the block's own background.
///
/// - The fingers on the trackpad move it one to one; past an end they meet the page's rubber band
///   (`rubberBand(_:dimension:)` with `limitPx` as the dimension), so the stretch rises ever more slowly and never
///   reaches `limitPx`. When they lift, a stretch springs back to the end with the page's spring.
/// - The system's momentum moves it one to one as macOS sends it. Momentum that runs into an end bounces: the block goes
///   on past the end at the momentum's speed and the page's spring brings it back. How far it goes is that speed's
///   travel against an undamped stop, through the same rubber band at half the limit, so even a very fast fling only
///   nudges past the end. The rest of that momentum moves nothing, so it bounces once. Momentum that arrives while the
///   block is stretched or springing back moves nothing either.
/// - A wheel step eases to its target with the page's wheel spring, held to the range, never past its target.
/// - A mouse drag holds it where the pointer has it (`hold(atPx:)`), stretched past an end; its release springs a
///   stretch back, or coasts on at the pointer's speed (`SidewaysFling`) and bounces at an end as momentum does.
///
/// Times are in seconds from any clock that only moves forward; an earlier time is taken as the latest one. Deltas
/// that are not finite are ignored. The model reads no clock and is deterministic.
public struct SidewaysMotion: Sendable {
  /// How far the block scrolls, and the rubber band's dimension: the stretch never reaches it.
  public let rangePx: Double
  public let limitPx: Double
  /// The offset with the stretch: outside `0...rangePx` while stretched.
  public private(set) var position: Double

  /// The block's offset, within `0...rangePx`.
  public var offset: Double { min(max(position, 0), rangePx) }
  /// How far the block shows past an end: negative before the start, positive past the end, otherwise 0.
  public var stretch: Double { position - offset }
  /// Whether a spring, a bounce or a coast is moving the block, so `step(to:)` has work to do.
  public var isAnimating: Bool { motion != .idle }

  /// The offset the fingers or the pointer would have without the rubber band: past an end, the distance behind the
  /// stretch. A drag that starts now starts from here.
  public var unstretchedOffset: Double {
    let cap = limitPx * ScrollModel.maxStretchFraction
    if position < 0 { return -rubberBandInverse(min(-position, cap), dimension: limitPx) }
    if position > rangePx { return rangePx + rubberBandInverse(min(position - rangePx, cap), dimension: limitPx) }
    return position
  }

  /// The longest the momentum's speed looks back.
  static let speedWindow = 0.05

  private enum Motion { case idle, wheel, back, coast }
  private var motion = Motion.idle
  private var velocity = 0.0
  /// The wheel spring's target, and the end a spring back or a bounce returns to.
  private var target = 0.0
  private var edge = 0.0
  private var fling: SidewaysFling?
  /// The time the animation has been simulated up to.
  private var clock: Double?
  private var latestTime = -Double.infinity
  private var tickTimes: [Double] = []
  /// The current momentum's recent deltas, for its speed when it runs into an end.
  private var momentumSamples: [(t: Double, delta: Double)] = []
  /// Set once the current momentum has bounced, or arrived with the block stretched: the rest of it moves nothing.
  private var momentumSpent = false

  /// A block scrolled `offsetPx` of `rangePx`, with a rubber band of `limitPx`.
  public init(offsetPx: Double, rangePx: Double, limitPx: Double) {
    self.rangePx = rangePx.isFinite ? max(0, rangePx) : 0
    self.limitPx = limitPx.isFinite ? max(0, limitPx) : 0
    position = 0
    position = clamped(offsetPx.isFinite ? offsetPx : 0)
  }

  // MARK: Input

  /// A precise trackpad event routed sideways, with its phases: `deltaPx` positive shows more of the right side.
  public mutating func nativeScroll(deltaPx: Double, phase: GesturePhase, momentum: GesturePhase, at t: Double) {
    let now = advanceTime(to: t)
    let delta = deltaPx.isFinite ? deltaPx : 0
    if phase != .none {
      // The fingers: a new gesture, whose momentum is still to come.
      momentumSpent = false
      momentumSamples.removeAll()
      if delta != 0 {
        pull(by: delta)
      } else if phase == .began {
        // Fingers touching take the block where it is.
        stopMotion()
      }
      if phase == .ended, stretch != 0 { startBack(at: now, velocity: 0) }
      return
    }
    if momentum != .none {
      applyMomentum(delta, at: now)
      return
    }
    // A precise event with no phase: one to one, held at the ends.
    guard delta != 0, stretch == 0 else { return }
    stopMotion()
    position = clamped(position + delta)
  }

  /// A wheel step of `byPx`: the block eases there, held to its range. Quick steps add up from the target.
  public mutating func wheel(byPx delta: Double, at t: Double) {
    let now = advanceTime(to: t)
    guard delta.isFinite, delta != 0 else { return }
    tickTimes.append(now)
    tickTimes.removeAll { now - $0 >= ScrollModel.rateWindow }
    let base = motion == .wheel ? target : offset
    if motion != .wheel {
      fling = nil
      velocity = 0
      clock = now
    }
    target = clamped(base + delta)
    motion = .wheel
  }

  /// A mouse drag has the block at `offsetPx` (unstretched): past an end it stretches as the fingers would.
  public mutating func hold(atPx offsetPx: Double) {
    guard offsetPx.isFinite else { return }
    stopMotion()
    position = stretched(offsetPx)
  }

  /// The mouse let go of the block, moving at `velocityPx` a second: a stretch springs back; otherwise it coasts.
  public mutating func release(velocityPx: Double, at t: Double) {
    let now = advanceTime(to: t)
    if stretch != 0 { return startBack(at: now, velocity: 0) }
    let coast = SidewaysFling(velocityPx: velocityPx, at: now)
    stopMotion()
    guard !coast.isDone else { return }
    fling = coast
    motion = .coast
    clock = now
  }

  /// Stops a coast or a wheel ease where the block is; a stretch still springs back.
  public mutating func stop() {
    if stretch != 0 {
      if motion != .back { startBack(at: latestTime, velocity: 0) }
    } else {
      stopMotion()
    }
  }

  // MARK: Animation

  /// Advances the animation to `t`. Returns true while anything is still moving. One call simulates at most 1/30 s.
  public mutating func step(to t: Double) -> Bool {
    let now = advanceTime(to: t)
    guard motion != .idle else {
      clock = now
      return false
    }
    if motion == .coast { return stepCoast(to: now) }
    var remaining = min(now - (clock ?? now), ScrollModel.maxStepInterval)
    clock = now
    let omega = motion == .back ? ScrollModel.springBackOmega : ScrollModel.tickOmega(ticks: tickTimes, at: now)
    while remaining > 0, motion != .idle {
      let h = min(remaining, ScrollModel.integrationStep)
      integrate(h, omega: omega)
      remaining -= h
    }
    if motion != .idle, abs(goal - position) < ScrollModel.restDistance, abs(velocity) < ScrollModel.restSpeed {
      position = goal
      stopMotion()
    }
    return motion != .idle
  }

  // MARK: Helpers

  private var goal: Double { motion == .back ? edge : target }

  private func clamped(_ value: Double) -> Double { min(max(value, 0), rangePx) }

  /// `offset` with the rubber band past either end; a block that does not scroll never stretches.
  private func stretched(_ offset: Double) -> Double {
    guard rangePx > 0 else { return 0 }
    if offset < 0 { return -rubberBand(-offset, dimension: limitPx) }
    if offset > rangePx { return rangePx + rubberBand(offset - rangePx, dimension: limitPx) }
    return offset
  }

  private mutating func advanceTime(to t: Double) -> Double {
    if t.isFinite {
      latestTime = max(latestTime, t)
    } else if !latestTime.isFinite {
      latestTime = 0
    }
    return latestTime
  }

  /// The fingers moved `delta`: from the unstretched offset, through the rubber band. Takes over from any animation.
  private mutating func pull(by delta: Double) {
    let next = unstretchedOffset + delta
    guard next.isFinite else { return }
    stopMotion()
    position = stretched(next)
  }

  private mutating func applyMomentum(_ delta: Double, at now: Double) {
    guard delta != 0 else { return }
    if momentumSpent || stretch != 0 || motion == .back {
      momentumSpent = true
      return
    }
    momentumSamples.append((now, delta))
    momentumSamples.removeAll { now - $0.t > Self.speedWindow }
    if motion != .idle { stopMotion() }
    let next = position + delta
    if next >= 0, next <= rangePx {
      position = next
      return
    }
    position = next < 0 ? 0 : rangePx
    momentumSpent = true
    bounce(speed: momentumSpeed(lastDelta: delta), at: now)
  }

  /// The momentum's speed over its recent deltas, in pixels a second; from one delta, as though they came at 120 Hz.
  private func momentumSpeed(lastDelta: Double) -> Double {
    guard momentumSamples.count >= 2, let first = momentumSamples.first, let last = momentumSamples.last else {
      return lastDelta * 120
    }
    let moved = momentumSamples.dropFirst().reduce(0) { $0 + $1.delta }
    let speed = moved / max(last.t - first.t, 1.0 / 240)
    return speed.sign == lastDelta.sign ? speed : lastDelta * 120
  }

  /// The block, at an end, goes on past it at `speed` and the page's spring brings it back. A critically damped spring
  /// starting at the end at speed `v` goes `v / (omega * e)` past it; that travel, through the rubber band at half the
  /// limit, is how far it goes.
  private mutating func bounce(speed: Double, at now: Double) {
    let outward: Double = position <= 0 && rangePx > 0 ? -1 : 1
    guard speed.isFinite, speed.sign == (outward < 0 ? .minus : .plus), rangePx > 0 else { return stopMotion() }
    let omega = ScrollModel.springBackOmega
    let reach = rubberBand(abs(speed) / (omega * M_E), dimension: limitPx / 2)
    startBack(at: now, velocity: outward * reach * omega * M_E)
  }

  /// Springs back to the nearest end with the page's spring, starting at `velocity`.
  private mutating func startBack(at now: Double, velocity: Double) {
    fling = nil
    edge = position < rangePx / 2 ? 0 : rangePx
    self.velocity = velocity
    motion = .back
    clock = now
  }

  private mutating func stepCoast(to now: Double) -> Bool {
    guard var coast = fling else {
      stopMotion()
      return false
    }
    let next = position + coast.step(to: now)
    fling = coast
    clock = now
    if next < 0 || next > rangePx {
      position = clamped(next)
      bounce(speed: coast.speed(at: now), at: now)
    } else {
      position = next
      if coast.isDone { stopMotion() }
    }
    return motion != .idle
  }

  private mutating func stopMotion() {
    motion = .idle
    velocity = 0
    fling = nil
  }

  /// One semi-implicit Euler step of a critically damped spring toward `goal`, as `ScrollModel` steps the page. It
  /// never passes the goal (it rests there if it would); a wheel ease stays within the range, and a bounce within the
  /// limit past its end.
  private mutating func integrate(_ h: Double, omega: Double) {
    let goal = self.goal, before = position
    velocity += (omega * omega * (goal - before) - 2 * omega * velocity) * h
    var after = before + velocity * h
    if motion == .wheel { after = min(max(after, min(0, before)), max(rangePx, before)) }
    if motion == .back { after = min(max(after, edge - limitPx), edge + limitPx) }
    if (before < goal && after >= goal) || (before > goal && after <= goal) {
      position = goal
      stopMotion()
    } else {
      position = after
    }
  }
}
