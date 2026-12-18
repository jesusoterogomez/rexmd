import AppKit
import RexmdScroll

/// One precise trackpad event, ready for `ScrollModel.nativeScroll`.
public struct NativeScrollEvent: Equatable, Sendable {
  /// Device pixels, positive when the content moves up (scrolling down the page).
  public var deltaPx: Double
  /// Device pixels, positive when the content moves left (showing more of a wide block's right side).
  public var deltaXPx: Double
  public var phase: GesturePhase
  public var momentum: GesturePhase

  public init(deltaPx: Double, deltaXPx: Double = 0, phase: GesturePhase, momentum: GesturePhase) {
    self.deltaPx = deltaPx
    self.deltaXPx = deltaXPx
    self.phase = phase
    self.momentum = momentum
  }

  /// The event for a scroll of `scrollingDeltaY` and `scrollingDeltaX` points, or nil when it has no precise deltas (a
  /// mouse wheel, which the terminal's wheel ticks already cover). Points become device pixels at `scale`, negated so
  /// that moving the fingers up scrolls down the page and moving them left shows more of the right.
  public init?(scrollingDeltaY: Double, scrollingDeltaX: Double = 0, hasPreciseDeltas: Bool, phase: NSEvent.Phase,
    momentumPhase: NSEvent.Phase, scale: Double)
  {
    guard hasPreciseDeltas else { return nil }
    self.init(
      deltaPx: -scrollingDeltaY * scale, deltaXPx: -scrollingDeltaX * scale, phase: Self.gesturePhase(phase),
      momentum: Self.gesturePhase(momentumPhase))
  }

  /// `.began`, `.changed` and `.stationary` (fingers resting) as themselves; `.ended` and `.cancelled` as `.ended`;
  /// `.mayBegin` (fingers touched, nothing moved yet) and no phase as `.none`.
  public static func gesturePhase(_ phase: NSEvent.Phase) -> GesturePhase {
    if phase.contains(.began) { return .began }
    if phase.contains(.ended) || phase.contains(.cancelled) { return .ended }
    if phase.contains(.changed) || phase.contains(.stationary) { return .changed }
    return .none
  }
}

/// Receives precise scroll events through a global event monitor. That needs no permission for scroll events and works
/// in an accessory `NSApplication`; `ScrollModel` decides which gestures belong to this pane. When the monitor cannot
/// be installed the viewer scrolls from the terminal's wheel ticks alone.
///
/// A global monitor hears every scroll on the system, in any app, and each event wakes the process. So once `follow` is
/// called the monitor is installed only while `ScrollMonitorScope` wants it (Rex in front, the pointer over the pane,
/// or a gesture it heard still under way) and removed otherwise, and only events sent to Rex's windows are passed on.
/// Until then it passes on every event (`rexmd doctor` listens that way).
@MainActor public final class NativeScrollMonitor {
  private var monitor: Any?
  private let scale: @MainActor () -> Double
  private let onEvent: @MainActor (NativeScrollEvent) -> Void
  private var scope = ScrollMonitorScope()
  /// `follow` was called: only events for Rex's windows are passed on.
  private var isScoped = false
  /// Whether each window, by window number, is Rex's: looked up once per window.
  private var rexWindows: [Int: Bool] = [:]
  /// The system refused the monitor once, or `stop` was called: it is not installed again.
  private var isDone = false

  /// Whether the monitor is installed now: once the system has refused it, never again.
  public var isInstalled: Bool { monitor != nil }

  /// `scale` gives the current display scale; `onEvent` gets each precise event, on the main thread. The monitor is
  /// installed at once.
  public init(scale: @escaping @MainActor () -> Double, onEvent: @escaping @MainActor (NativeScrollEvent) -> Void) {
    self.scale = scale
    self.onEvent = onEvent
    install()
  }

  /// Installs the monitor or removes it, as the scope wants at `t`: with Rex in front (`rexIsFrontmost`), with the
  /// pointer over the pane as the terminal's reports have it (`pointerOverPane`), or while a gesture it heard is under
  /// way. Cheap when nothing changes; call it once a frame.
  func follow(rexIsFrontmost: Bool, pointerOverPane: Bool, at t: Double) {
    isScoped = true
    let wanted = scope.wanted(rexIsFrontmost: rexIsFrontmost, pointerOverPane: pointerOverPane, at: t)
    if wanted, monitor == nil {
      install()
    } else if !wanted, let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
  }

  public func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    isDone = true
  }

  private func install() {
    guard !isDone else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      let deltaY = Double(event.scrollingDeltaY), deltaX = Double(event.scrollingDeltaX)
      let precise = event.hasPreciseScrollingDeltas
      let phase = event.phase, momentum = event.momentumPhase, window = event.windowNumber
      // Global monitors call back on the main thread.
      MainActor.assumeIsolated {
        // With Rex in front, an inactive window of another app under the pointer still scrolls: its events go.
        guard let self, !self.isScoped || self.isRexWindow(window),
          let native = NativeScrollEvent(
            scrollingDeltaY: deltaY, scrollingDeltaX: deltaX, hasPreciseDeltas: precise, phase: phase,
            momentumPhase: momentum, scale: self.scale())
        else { return }
        self.scope.note(phase: native.phase, momentum: native.momentum, at: monotonicSeconds())
        self.onEvent(native)
      }
    }
    if monitor == nil { isDone = true }
  }

  /// Whether the window numbered `number`, which a scroll event was sent to, is Rex's. One that cannot be told (no
  /// window, a window gone, an owner with no bundle id) counts as Rex's, so no event of Rex's is lost.
  private func isRexWindow(_ number: Int) -> Bool {
    guard number > 0 else { return true }
    if let known = rexWindows[number] { return known }
    let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]]
    let owner = info?.first?[kCGWindowOwnerPID as String] as? pid_t
    let isRex = owner.map { isRexApp(bundleID: NSRunningApplication(processIdentifier: $0)?.bundleIdentifier) } ?? true
    if rexWindows.count >= 256 { rexWindows.removeAll() }
    rexWindows[number] = isRex
    return isRex
  }
}

/// The scope's timing, in seconds.
enum ScrollMonitorTiming {
  /// How long fingers that lifted keep the monitor for the momentum that may follow them (it starts within a frame or
  /// two).
  static let liftSeconds = 0.3
}

/// When the system-wide scroll monitor is installed (`NativeScrollMonitor.follow`). Scrolling this pane takes Rex in
/// front, or Rex's window under the pointer (macOS scrolls an inactive window there too): so the monitor is wanted
/// with Rex in front, and with the pointer over the pane as the terminal reports it (its first report, at the latest
/// the first wheel tick of a gesture in an inactive Rex window, installs it, and the gesture's later events come with
/// their distances and phases). A gesture it heard keeps it until the gesture and its momentum end, so Rex going to
/// the back mid-gesture loses nothing. Otherwise other apps' scrolling would wake the viewer for every event.
struct ScrollMonitorScope {
  /// A gesture or its momentum is under way, as far as the events heard say.
  private var isOpen = false
  /// When its fingers lifted, while no momentum has followed yet.
  private var liftedAt: Double?

  /// A precise event heard at `t`. Events with no phase (a device that gives none) say nothing of a gesture.
  mutating func note(phase: GesturePhase, momentum: GesturePhase, at t: Double) {
    switch (phase, momentum) {
    case (.none, .none): return
    case (.ended, _):
      isOpen = true
      liftedAt = t
    case (.none, .ended):
      isOpen = false
      liftedAt = nil
    default:
      // A gesture or momentum that began or goes on, also one whose start was not heard.
      isOpen = true
      liftedAt = nil
    }
  }

  /// Whether the monitor should be installed at `t`.
  func wanted(rexIsFrontmost: Bool, pointerOverPane: Bool, at t: Double) -> Bool {
    if rexIsFrontmost || pointerOverPane { return true }
    guard isOpen else { return false }
    return liftedAt.map { t - $0 < ScrollMonitorTiming.liftSeconds } ?? true
  }
}
