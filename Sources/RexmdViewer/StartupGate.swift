import RexmdTerminal

/// Holds the first paint back until the pane has its real size.
///
/// A new Rex pane reports 80x24 cells of 8x16 px before Rex.app has shown it, and its size can change a few times
/// while it settles. The gate opens on a size that is not that default and has stayed the same for `stableFor`
/// seconds. A missing size or the default restarts the wait.
public struct StartupGate {
  private let stableFor: Double
  /// The size being watched and when it was first seen.
  private var candidate: (size: PaneSize, since: Double)?

  /// When the size being watched was first seen, nil while none is watched. Once the gate has opened, this is when the
  /// size it opened on arrived.
  public var watchedSince: Double? { candidate?.since }

  public init(stableFor: Double = 0.05) {
    self.stableFor = stableFor
  }

  /// Feed every size read. Returns the size to use once it is real and has not changed for `stableFor`.
  public mutating func observe(_ size: PaneSize?, at t: Double) -> PaneSize? {
    guard let size, !size.isRexDefault else {
      candidate = nil
      return nil
    }
    guard let candidate, candidate.size == size else {
      candidate = (size, t)
      return nil
    }
    return t - candidate.since >= stableFor ? size : nil
  }
}
