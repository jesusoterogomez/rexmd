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

/// Receives every precise scroll event on the system, over any window, through a global event monitor. That needs no
/// permission for scroll events and works in an accessory `NSApplication`; `ScrollModel` decides which gestures belong
/// to this pane. When the monitor cannot be installed the viewer scrolls from the terminal's wheel ticks alone.
@MainActor public final class NativeScrollMonitor {
  private var monitor: Any?

  /// Whether the system accepted the monitor.
  public var isInstalled: Bool { monitor != nil }

  /// `scale` gives the current display scale; `onEvent` gets each precise event, on the main thread.
  public init(scale: @escaping @MainActor () -> Double, onEvent: @escaping @MainActor (NativeScrollEvent) -> Void) {
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { event in
      let deltaY = Double(event.scrollingDeltaY), deltaX = Double(event.scrollingDeltaX)
      let precise = event.hasPreciseScrollingDeltas
      let phase = event.phase, momentum = event.momentumPhase
      // Global monitors call back on the main thread.
      MainActor.assumeIsolated {
        guard
          let native = NativeScrollEvent(
            scrollingDeltaY: deltaY, scrollingDeltaX: deltaX, hasPreciseDeltas: precise, phase: phase,
            momentumPhase: momentum, scale: scale())
        else { return }
        onEvent(native)
      }
    }
  }

  public func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}
