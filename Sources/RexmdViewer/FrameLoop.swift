/// How often the viewer's loop runs a frame (`Viewer+Loop.swift`).
public enum LoopRate: Equatable, Sendable {
  /// Every 8 ms: something moves, input came in a moment ago, or work is left for the next frames.
  case frames
  /// A few times a second: the pointer is over the pane, so its leaving (which the terminal does not report) and the
  /// swipe guard's lease are checked.
  case watch
  /// Once a second: only the theme's and the display scale's checks, and anything a wake asks for.
  case rest

  /// Seconds between frames.
  public var interval: Double {
    switch self {
    case .frames: 0.008
    case .watch: 0.25
    case .rest: 1.0
    }
  }

  /// How late the system may run a frame, to coalesce it with other wakeups: none to speak of at full rate.
  public var leeway: Double {
    switch self {
    case .frames: 0.001
    case .watch: 0.05
    case .rest: 0.2
    }
  }

  /// How often the display scale is checked (a window list from the window server, a few milliseconds each): once a
  /// second, or every 5 s while resting. A pane moved to a display of another scale gets a new size from Rex, which is
  /// checked at once.
  public var scaleCheckSeconds: Double { self == .rest ? 5 : 1 }

  /// How long frames run after the latest input: hover effects follow the pointer and its leaving the pane right after
  /// its last report is caught at once.
  public static let afterInputSeconds = 0.5
  /// How long before the first paint frames run while the pane has no size of its own: after that, a new size wakes
  /// the loop (SIGWINCH), and it only looks now and then.
  public static let startupPatienceSeconds = 2.0
}

/// What the loop's rate depends on, gathered by the viewer at the end of each frame.
public struct LoopDemand: Equatable, Sendable {
  /// The first paint is done.
  public var isPainted = false
  /// Before the first paint: since when the pane has had no size of its own (none, or Rex's 80x24 default); nil while
  /// it has one.
  public var awaitsPaneSizeSince: Double?
  /// Something moves on its own: a spring, momentum or the rubber band, `G` heading for the end, a fade, a fling, a
  /// sliding diagram, a drag, a note in the bar.
  public var isMoving = false
  /// Work is left for the next frames: layout, pages being replaced, a search, tiles to make or prepare, commands or a
  /// frame the terminal has not taken yet, or a frame asked for (`Viewer.wake`).
  public var hasWork = false
  /// When the latest input (keys, clicks, pointer motion, a gesture that moved something) came in.
  public var lastInputAt = -Double.infinity
  /// Frames asked for until this time (`Viewer.needFrames(until:)`).
  public var framesUntil = -Double.infinity
  /// The pointer is over the pane, as far as the viewer knows: a hover or the swipe guard follows it.
  public var pointerOverPane = false
  /// A hint that lights up while Cmd is held shows (a hovered link that opens with Cmd, the file path), and nothing
  /// reports Cmd's changes: it is read every frame.
  public var watchesCommandKey = false

  public init() {}
}

/// The rate the loop runs at, from `demand` at time `now`: frames while anything moves, works or was just touched, or
/// before the first paint (unless the pane has long had no size); a few a second while the pointer rests over the pane;
/// otherwise once a second.
public func loopRate(for demand: LoopDemand, at now: Double) -> LoopRate {
  let recentInput = now - demand.lastInputAt < LoopRate.afterInputSeconds || now < demand.framesUntil
  if !demand.isPainted {
    if recentInput { return .frames }
    guard let since = demand.awaitsPaneSizeSince else { return .frames }
    return now - since < LoopRate.startupPatienceSeconds ? .frames : .watch
  }
  if demand.isMoving || demand.hasWork || recentInput || demand.watchesCommandKey { return .frames }
  return demand.pointerOverPane ? .watch : .rest
}
