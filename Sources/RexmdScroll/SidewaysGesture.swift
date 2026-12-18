/// Splits trackpad gestures between scrolling the page and scrolling a wide code block sideways, and tells a terminal
/// wheel tick that only marks a gesture as over this pane from one that scrolls on its own.
///
/// A gesture can go sideways only while the caller says something under the pointer can (`canGoSideways`: a code block
/// wider than its box); otherwise its axis is vertical at once and the page scrolls exactly as it would without this
/// model. Over such a block the axis is decided once the fingers have moved `decisionDistancePx` (summed over both
/// axes), or when they lift sooner, and is kept for the rest of the gesture and its momentum: sideways when the
/// horizontal movement is more than twice the vertical, else vertical. Until then the gesture moves nothing; what it
/// moved is handed out along the axis once decided. Momentum takes the axis of the gesture whose fingers lifted last,
/// so momentum still arriving from a sideways gesture while new fingers touch stays sideways. A precise event with no
/// phase at all is routed on its own by the same rule.
///
/// Trackpad events come from a system-wide monitor and do not say which pane they are over. A terminal wheel tick (any
/// direction) within 0.15 s of the latest trackpad event marks the current gesture as over this pane
/// (`isClaimed`), as `ScrollModel` claims vertical gestures, and is not a scroll of its own; a tick with no trackpad
/// event in the previous 0.15 s is a plain wheel tick. A new gesture starts unclaimed.
///
/// Times are in seconds from any clock that only moves forward; an earlier time is taken as the latest one. Deltas
/// that are not finite count as 0. The model reads no clock and is deterministic.
public struct SidewaysGesture: Sendable {
  public enum Axis: Sendable { case vertical, horizontal }

  /// The current gesture's axis, nil until decided (and for events with no phase).
  public private(set) var axis: Axis?
  /// Whether a terminal wheel tick said the current gesture is over this pane.
  public private(set) var isClaimed = false
  /// Whether the latest routed event belongs to a sideways gesture or its momentum, even one that moved nothing (the
  /// fingers lifting, the momentum ending), so the block's motion sees every phase. False while the axis is open.
  public private(set) var routesSideways = false

  private let decisionDistancePx: Double
  /// What the current gesture moved before its axis was decided.
  private var pendingX = 0.0, pendingY = 0.0
  /// The axis of the gesture whose fingers lifted last, which its momentum follows.
  private var momentumAxis: Axis = .vertical
  private var lastNative = -Double.infinity
  private var lastTick = -Double.infinity
  private var latestTime = -Double.infinity

  /// The window in which a tick and a trackpad event belong to the same gesture, as in `ScrollModel`.
  public static let claimWindow = 0.15

  /// `decisionDistancePx`: how far, in device pixels, a gesture moves before its axis is decided.
  public init(decisionDistancePx: Double) {
    self.decisionDistancePx = max(0, decisionDistancePx.isFinite ? decisionDistancePx : 0)
  }

  /// Whether a movement of `dx`, `dy` is sideways: its horizontal part more than twice its vertical part.
  public static func isSideways(dx: Double, dy: Double) -> Bool {
    abs(dx) > 2 * abs(dy)
  }

  /// Whether an event with these phases could start or decide an axis, so the caller has to say whether a block under
  /// the pointer can go sideways; momentum and a decided gesture need no answer.
  public func needsSidewaysTarget(phase: GesturePhase, momentum: GesturePhase) -> Bool {
    switch (phase, momentum) {
    case (.none, .none): true
    case (.none, _): false
    case (.began, _): true
    default: axis == nil
    }
  }

  /// A precise trackpad event: the part that scrolls the page (pass it to `ScrollModel.nativeScroll` with the event's
  /// phases, even when 0, so the scroll model follows the gesture) and the part that scrolls a block sideways.
  /// `canGoSideways` matters only while `needsSidewaysTarget` is true.
  public mutating func route(
    deltaXPx: Double, deltaYPx: Double, phase: GesturePhase, momentum: GesturePhase, canGoSideways: Bool, at t: Double
  ) -> (vertical: Double, horizontal: Double) {
    let now = advanceTime(to: t)
    let dx = deltaXPx.isFinite ? deltaXPx : 0, dy = deltaYPx.isFinite ? deltaYPx : 0
    lastNative = now
    switch (phase, momentum) {
    case (.none, .none):
      // No gesture: each event on its own, claimed only by a tick right before it.
      axis = nil
      isClaimed = now - lastTick < Self.claimWindow
      routesSideways = canGoSideways && Self.isSideways(dx: dx, dy: dy)
      return routesSideways ? (0, dx) : (dy, 0)
    case (.none, _):
      routesSideways = momentumAxis == .horizontal
      return routesSideways ? (0, dx) : (dy, 0)
    default:
      break
    }
    if phase == .began {
      axis = nil
      isClaimed = false
      pendingX = 0
      pendingY = 0
    }
    var moved = (x: dx, y: dy)
    if axis == nil {
      pendingX += dx
      pendingY += dy
      if canGoSideways {
        guard abs(pendingX) + abs(pendingY) >= decisionDistancePx || phase == .ended else {
          routesSideways = false
          return (0, 0)
        }
      }
      axis = canGoSideways && Self.isSideways(dx: pendingX, dy: pendingY) ? .horizontal : .vertical
      moved = (pendingX, pendingY)
      pendingX = 0
      pendingY = 0
    }
    if phase == .ended, let axis { momentumAxis = axis }
    routesSideways = axis == .horizontal
    return routesSideways ? (0, moved.x) : (moved.y, 0)
  }

  /// A terminal wheel tick, in any direction. Returns true for a plain wheel tick, which scrolls on its own; false for
  /// a tick within 0.15 s of the latest trackpad event, which marks the current gesture as over this pane instead.
  public mutating func tick(at t: Double) -> Bool {
    let now = advanceTime(to: t)
    lastTick = now
    guard now - lastNative >= Self.claimWindow else {
      isClaimed = true
      return false
    }
    return true
  }

  private mutating func advanceTime(to t: Double) -> Double {
    if t.isFinite {
      latestTime = max(latestTime, t)
    } else if !latestTime.isFinite {
      latestTime = 0
    }
    return latestTime
  }
}
