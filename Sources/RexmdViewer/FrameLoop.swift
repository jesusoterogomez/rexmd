/// How often the viewer's loop runs a frame (`Viewer+Loop.swift`).
public enum LoopRate: Equatable, Sendable {
  /// On every refresh of the display showing Rex's window (`FramePacing`), or every 8 ms while that display is not
  /// known: something moves, input came in a moment ago, or work is left for the next frames.
  case frames
  /// A few times a second: the pointer is over the pane, so its leaving (which the terminal does not report) and the
  /// swipe guard's lease are checked.
  case watch
  /// Once a second: only the theme's and the display scale's checks, and anything a wake asks for.
  case rest

  /// Seconds between the timer's frames. At full rate the display's refresh runs frames instead when it is known, and
  /// the timer only stands in for it (`FramePacing.fallbackSeconds`).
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

/// Frames at full rate follow the refresh of the display showing Rex's window, through a display link of that display:
/// one frame per refresh, right after it and drawn for its time, so each refresh shows the page as far along as the
/// time since the last (an 8 ms timer beats against a 120 Hz display's 8.33 ms, now and then showing a frame twice or
/// skipping one, and on a 60 Hz display draws frames that are never shown). While the display is not known (no Rex
/// window found yet), the timer runs frames every 8 ms.
public enum FramePacing {
  /// While the display link runs frames, the timer fires this often and runs one only when the link has run none for
  /// this long, as when its display sleeps or is gone: frames go on, more slowly, until the next display check moves
  /// the link to the display showing Rex.
  public static let fallbackSeconds = 0.05
  /// The slowest and fastest refresh periods taken from a display link; outside them the timer's 8 ms is used.
  static let periodRange = (1.0 / 240)...(1.0 / 24)

  /// Whether the timer, firing at `now`, runs a frame: always, except at full rate while a display link runs frames and
  /// ran one less than `fallbackSeconds` ago. `lastDisplayFrameAt` is nil without a display link.
  public static func timerRunsFrame(rate: LoopRate, lastDisplayFrameAt: Double?, at now: Double) -> Bool {
    guard rate == .frames, let last = lastDisplayFrameAt else { return true }
    return now - last >= fallbackSeconds
  }

  /// The time between frames at full rate: the display's refresh period (`displayPeriod`, nil without a display link),
  /// or the timer's 8 ms.
  public static func frameSeconds(displayPeriod: Double?) -> Double {
    guard let period = displayPeriod, periodRange.contains(period) else { return LoopRate.frames.interval }
    return period
  }

  /// How long after the latest frame input runs one at once at full rate (`framesAfterInput`): one timer period, or
  /// with a display link a period and a half, so input waits for the next refresh's frame unless the link is late.
  public static func inputPeriod(displayPeriod: Double?) -> Double {
    displayPeriod == nil ? LoopRate.frames.interval : 1.5 * frameSeconds(displayPeriod: displayPeriod)
  }

  /// The time a frame is drawn for: the display refresh that ran it (`refreshedAt`), so a frame the system ran late
  /// still shows the page where it is at that refresh, or `now` for a frame the timer or input ran. Never later than
  /// now, nor earlier than the last frame's time (`lastFrameAt`), so time never runs backwards.
  public static func frameTime(refreshedAt: Double?, now: Double, lastFrameAt: Double) -> Double {
    max(min(refreshedAt ?? now, now), lastFrameAt)
  }

  /// The display to follow after a check that measured `measured`: the measured one, or `current` when the check found
  /// no Rex window, so a window briefly off screen never stops the display link.
  public static func display(current: UInt32?, measured: UInt32?) -> UInt32? {
    measured ?? current
  }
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
