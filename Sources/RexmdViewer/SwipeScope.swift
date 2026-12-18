import CoreGraphics
import RexmdScroll

// Where Rex's sidebar swipe is paused (SwipeGuard.swift): only where a sideways swipe means something to rexmd. That is
// over a drawn diagram (a click opens it, and a wide one scrolls sideways), over a code block that scrolls sideways,
// and anywhere in the pane while the diagram viewer is open. Elsewhere the swipe shows or hides Rex's sidebar as usual.

/// The scope's timings, in seconds.
enum SwipeScopeTiming {
  /// How long the pause stays after the pointer leaves a target, so moving to a neighbouring one, or crossing a gap,
  /// does not switch twice.
  static let graceSeconds = 0.4
  /// How long a gesture whose fingers lifted holds the pause while waiting for its momentum.
  static let liftSeconds = 0.2
  /// How long a gesture holds it with no event at all: its end was lost.
  static let staleSeconds = 2.0
}

/// Whether Rex's sidebar swipe should be paused, the pointer being over this pane with Rex in front: the pointer, at
/// page point `pointer` (nil off the page area, or over the find panel), is within `marginPx` of one of `targets` (the
/// page rects of diagrams and of code blocks that scroll sideways); or the diagram viewer is open; or the pause is
/// `holding` (a trackpad gesture that started with it, or a diagram held by the mouse); or the pointer left a target
/// less than `SwipeScopeTiming.graceSeconds` ago (`sinceLeaving`).
func swipePauseWanted(
  pointer: CGPoint?, targets: [CGRect], marginPx: Double, viewerOpen: Bool, holding: Bool, sinceLeaving: Double
) -> Bool {
  if viewerOpen || holding || sinceLeaving < SwipeScopeTiming.graceSeconds { return true }
  guard let pointer else { return false }
  return targets.contains { $0.insetBy(dx: -marginPx, dy: -marginPx).contains(pointer) }
}

/// A trackpad gesture, with its momentum, that began while the swipe was paused: the pause holds until it ends, so
/// Rex's sidebar swipe never comes back in the middle of one. Events come from the system-wide monitor.
struct SwipeGestureHold {
  /// A gesture or its momentum is under way, and whether it holds the pause.
  private var isOpen = false
  private var holds = false
  /// The fingers lifted: momentum may follow.
  private var lifted = false
  private var lastEventAt = -Double.infinity

  /// A trackpad event at `t`, with the pause `paused` (asked of the guard) then.
  mutating func note(phase: GesturePhase, momentum: GesturePhase, paused: Bool, at t: Double) {
    guard phase != .none || momentum != .none else { return }
    lastEventAt = t
    switch (phase, momentum) {
    case (.began, _):
      isOpen = true
      holds = paused
      lifted = false
    case (.ended, _):
      lifted = true
    case (_, .began):
      // Momentum carries on the gesture it follows.
      holds = (isOpen && holds) || paused
      isOpen = true
      lifted = false
    case (_, .ended):
      isOpen = false
      holds = false
    default:
      // A gesture whose start was missed counts from here.
      if !isOpen {
        isOpen = true
        holds = paused
      }
    }
  }

  /// Whether the gesture holds the pause at `t`.
  func isHolding(at t: Double) -> Bool {
    guard isOpen, holds else { return false }
    return t - lastEventAt < (lifted ? SwipeScopeTiming.liftSeconds : SwipeScopeTiming.staleSeconds)
  }
}

/// The scope from frame to frame: when the pointer was last over a target, for the grace, and the gesture's hold.
struct SwipeScope {
  var gesture = SwipeGestureHold()
  private var lastOverAt = -Double.infinity

  /// Whether the pause is wanted at `t`. Out of the pane (or with another app in front) it never is, at once, and the
  /// grace is forgotten. `blockMoving`: a diagram is held by the mouse, or a block is still moving sideways on its own
  /// (a bounce at an end, a spring back from a stretch, a coast), which is part of the gesture that moved it.
  mutating func wanted(
    inPane: Bool, pointer: CGPoint?, targets: [CGRect], marginPx: Double, viewerOpen: Bool, blockMoving: Bool,
    at t: Double
  ) -> Bool {
    guard inPane else {
      lastOverAt = -.infinity
      return false
    }
    let holding = blockMoving || gesture.isHolding(at: t)
    let isOver = swipePauseWanted(
      pointer: pointer, targets: targets, marginPx: marginPx, viewerOpen: viewerOpen, holding: holding,
      sinceLeaving: .infinity)
    if isOver { lastOverAt = t }
    return isOver || t - lastOverAt < SwipeScopeTiming.graceSeconds
  }
}

/// Where the system pointer, now at `screen` (points, origin at the bottom left), is in the pane, in pane pixels: the
/// terminal's latest report had it at pane pixel `reportedPane` when the system had it at `reportedScreen`, at `scale`
/// pixels per point. Nil before any report.
func panePosition(
  at screen: CGPoint, reportedScreen: CGPoint?, reportedPane: (x: Int, y: Int)?, scale: Double
) -> (x: Double, y: Double)? {
  guard let reportedScreen, let reportedPane, scale > 0 else { return nil }
  let left = reportedScreen.x - Double(reportedPane.x) / scale
  let top = reportedScreen.y + Double(reportedPane.y) / scale
  return ((screen.x - left) * scale, (top - screen.y) * scale)
}
