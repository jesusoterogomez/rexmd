import Foundation

/// A mouse drag that moves a wide block (a diagram wider than its column) sideways.
///
/// The press is a click until the pointer moves more than `slopPx` from it on either axis; from then on it is a drag,
/// and the block's offset follows the pointer's horizontal movement one to one (moving the pointer right shows more of
/// the left side); vertical movement moves nothing. On release, a drag whose pointer was still moving flings the block
/// on at the pointer's speed (`SidewaysFling`).
///
/// Times are in seconds from any clock that only moves forward. The model reads no clock and is deterministic.
public struct SidewaysDrag: Sendable {
  public private(set) var isDragging = false
  private let startX, startY: Int
  private let startOffset: Double
  private let slopPx: Int
  /// The pointer's recent places, for the release's speed.
  private var samples: [(t: Double, x: Int)] = []

  /// How far back the release's speed looks, and how long the pointer may have rested before the release for it to fling.
  static let speedWindow = 0.1
  static let restBeforeRelease = 0.05

  /// A press at (`x`, `y`) on a block scrolled `offsetPx` sideways.
  public init(x: Int, y: Int, offsetPx: Double, slopPx: Int, at t: Double) {
    startX = x
    startY = y
    startOffset = offsetPx
    self.slopPx = max(0, slopPx)
    samples = [(t, x)]
  }

  /// The pointer moved to (`x`, `y`): the block's offset from now on, or nil while the press is still a click.
  public mutating func move(x: Int, y: Int, at t: Double) -> Double? {
    if !isDragging {
      guard abs(x - startX) > slopPx || abs(y - startY) > slopPx else { return nil }
      isDragging = true
    }
    samples.append((t, x))
    samples.removeAll { t - $0.t > Self.speedWindow }
    return startOffset - Double(x - startX)
  }

  /// The block's speed at a release at `t`, in pixels a second, positive showing more of the right side: the pointer's
  /// speed over its last `speedWindow`, or 0 for a click, or when the pointer rested before the release.
  public func releaseVelocity(at t: Double) -> Double {
    guard isDragging, let last = samples.last, t - last.t <= Self.restBeforeRelease,
      let first = samples.first(where: { last.t - $0.t <= Self.speedWindow }), last.t > first.t
    else { return 0 }
    return -Double(last.x - first.x) / (last.t - first.t)
  }
}

/// The coast after a drag's release: the block goes on at the release's speed, slowing down exponentially, and stops
/// once slower than `stopSpeed`.
public struct SidewaysFling: Sendable {
  private let velocity: Double
  private let start: Double
  private var last: Double

  /// The speed's decay time, and the speed below which it stops (and below which a release does not fling).
  static let decaySeconds = 0.325
  static let stopSpeed = 40.0

  public init(velocityPx: Double, at t: Double) {
    velocity = velocityPx.isFinite ? velocityPx : 0
    start = t
    last = t
  }

  /// Whether it has stopped.
  public var isDone: Bool { abs(speed(at: last)) < Self.stopSpeed }

  /// The distance the block moves from the last step to `t`.
  public mutating func step(to t: Double) -> Double {
    guard !isDone, t > last else { return 0 }
    let distance = travelled(at: t) - travelled(at: last)
    last = t
    return distance
  }

  /// Its speed at `t`, in pixels a second.
  func speed(at t: Double) -> Double { velocity * exp(-(t - start) / Self.decaySeconds) }

  private func travelled(at t: Double) -> Double {
    velocity * Self.decaySeconds * (1 - exp(-(t - start) / Self.decaySeconds))
  }
}
