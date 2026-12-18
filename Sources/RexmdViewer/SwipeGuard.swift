import AppKit
import Foundation
import RexmdSetup
import os

/// Pauses Rex's sidebar swipe while the pointer is over a diagram or a code block that scrolls sideways in this pane,
/// or over the pane while the diagram viewer is open (see `SwipeScope`, `SwipeGuardStore` and swipeGuardStep): Rex acts
/// on a two-finger sideways swipe before rexmd sees it, so sideways scrolling would show or hide Rex's sidebar.
///
/// Every switch runs on the guard's own queue, never on the frame thread. One runs at a time and the latest ask wins:
/// a pointer that comes and goes between two runs costs nothing.
final class SwipeGuard: Sendable {
  let store: SwipeGuardStore
  /// False with `REXMD_SWIPE_GUARD=0`: the pointer is not followed. Pauses left by others are still ended at start.
  let isEnabled: Bool
  /// This `rexmd`, to start the watchdog.
  let executable: URL?
  private let queue = DispatchQueue(label: "rexmd.swipe-guard", qos: .utility)
  private struct Shared {
    var wanted = false
    var pending = false
    var isRunning = false
    var isFinished = false
    /// Whether this pane ever asked for the pause, so it has something to end.
    var hasEntered = false
  }
  private let shared = OSAllocatedUnfairLock(initialState: Shared())

  init(store: SwipeGuardStore, isEnabled: Bool, executable: URL?) {
    self.store = store
    self.isEnabled = isEnabled
    self.executable = executable
  }

  static func fromEnvironment() -> SwipeGuard {
    let environment = ProcessInfo.processInfo.environment
    return SwipeGuard(
      store: .system(environment: environment, log: { ViewerLog.write("swipe guard: \($0)") }),
      isEnabled: swipeGuardEnabled(environment: environment), executable: Bundle.main.executableURL)
  }

  /// Runs `work` on the guard's queue, ahead of every switch asked for after this: the key block's refresh at start
  /// (Viewer+KeyBlock.swift), so the first switch looks up Rex's actions once the refresh is done.
  func runBeforeSwitches(_ work: @escaping @Sendable () -> Void) {
    queue.async(execute: work)
  }

  /// Ends a pause whose owner is gone or whose lease ran out (a viewer killed outright, with no watchdog left).
  /// A restore deferred for a detached window in front is left to the watchdog, which waits for a main window.
  func recoverAtStart() {
    queue.async { [store, executable] in
      store.perform(.recover) { result in
        guard swipeGuardRecoveryNeedsWatchdog(result), let executable else { return }
        SwipeWatchdog.ensureRunning(store: store, executable: executable) { ViewerLog.write("swipe guard: \($0)") }
      }
    }
  }

  /// Asks for the pause (`inside`, also a renewal of its lease) or its end, and returns at once.
  func request(inside: Bool) {
    guard isEnabled else { return }
    let start = shared.withLock { shared -> Bool in
      guard !shared.isFinished else { return false }
      shared.wanted = inside
      shared.pending = true
      guard !shared.isRunning else { return false }
      shared.isRunning = true
      return true
    }
    if start { queue.async { self.run() } }
  }

  private func run() {
    while true {
      let next = shared.withLock { shared -> (inside: Bool, hasEntered: Bool)? in
        guard shared.pending, !shared.isFinished else {
          shared.isRunning = false
          return nil
        }
        shared.pending = false
        if shared.wanted { shared.hasEntered = true }
        return (shared.wanted, shared.hasEntered)
      }
      guard let next else { return }
      // A leave before any enter has nothing to end.
      if next.inside || next.hasEntered { act(inside: next.inside) }
    }
  }

  private func act(inside: Bool) {
    let result = store.perform(inside ? .enter : .leave) { result in
      // A pause this pane holds has a watchdog, for when this process cannot end it.
      guard inside, let record = result.after, record.owner == store.pid, let executable else { return }
      SwipeWatchdog.ensureRunning(store: store, executable: executable) { ViewerLog.write("swipe guard: \($0)") }
    }
    if swipeGuardRetriesLeave(inside: inside, result: result, pid: store.pid) {
      queue.asyncAfter(deadline: .now() + SwipeGuardTiming.detachedRetrySeconds) { self.retryLeave() }
    }
  }

  /// Tries a restore deferred for a detached window again, unless the pointer came back (the pause is wanted again) or
  /// a switch is already asked for or under way, which answers for itself.
  private func retryLeave() {
    let start = shared.withLock { shared -> Bool in
      guard !shared.isFinished, !shared.wanted, !shared.pending, !shared.isRunning else { return false }
      shared.pending = true
      shared.isRunning = true
      return true
    }
    if start { run() }
  }

  /// Ends this pane's pause before the viewer exits, waiting for a switch under way. From any thread but the guard's
  /// queue; at most `rex`'s timeout.
  func finish() {
    let hasEntered = shared.withLock { shared -> Bool in
      shared.isFinished = true
      return shared.hasEntered
    }
    guard hasEntered else { return }
    queue.sync { [store] in _ = store.perform(.leave) }
  }
}

/// The pointer as the guard sees it, on the main thread.
struct SwipeGuardPointer {
  /// A report from the terminal placed the pointer over the pane, and it has not left since.
  var isOver = false
  /// The latest report: the pane position, and the system pointer's place on screen then.
  var pane: (x: Int, y: Int)?
  var screen: CGPoint?
  /// What was last asked of the guard (nil before the first ask), and when.
  var requested: Bool?
  var requestedAt = -Double.infinity
  /// Where in the pane the pause applies, and the grace and gesture that keep it (SwipeScope.swift).
  var scope = SwipeScope()
}

/// What to ask of the guard this frame: `true` for the pause (or its renewal, once every
/// `SwipeGuardTiming.renewSeconds` while the pointer stays), `false` for its end, nil for nothing.
func swipeGuardRequest(wanted: Bool, requested: Bool?, requestedAt: Double, now: Double) -> Bool? {
  if wanted != (requested ?? false) { return wanted }
  if wanted, now - requestedAt >= SwipeGuardTiming.renewSeconds { return true }
  return nil
}

/// Whether this pane (`pid`) tries its restore again after `result`, a switch for the pointer `inside` or not: a
/// restore deferred for a detached window in front, of a pause this pane still holds. It is tried every
/// `SwipeGuardTiming.detachedRetrySeconds` until a main window is in front (or the runner falls back after a minute).
func swipeGuardRetriesLeave(inside: Bool, result: SwipeGuardResult, pid: Int32) -> Bool {
  !inside && result.deferred && result.after?.owner == pid
}

/// Whether the app `bundleID` is Rex. An app that gives none is taken to be Rex, so the guard never stops for want of
/// an id.
func isRexApp(bundleID: String?) -> Bool {
  guard let bundleID else { return true }
  return bundleID == RexSidebarSwipe.bundleID || bundleID.hasPrefix(RexSidebarSwipe.bundleID + ".")
}

extension Viewer {
  /// Starts the guard: ends a pause left behind, ends this pane's pause on the way out, and follows which app is in
  /// front (another app in front ends the pause; the pointer's next report over the pane, or Rex back in front with the
  /// pointer still over it, starts it again).
  func startSwipeGuard() {
    let swipeGuard = swipeGuard
    swipeGuard.recoverAtStart()
    terminal.onLeave { swipeGuard.finish() }
    rexIsFrontmost = isRexApp(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      let isRex = isRexApp(bundleID: app?.bundleIdentifier)
      MainActor.assumeIsolated {
        self?.rexIsFrontmost = isRex
        self?.wake()
      }
    }
  }

  /// A report from the terminal at pane position (`x`, `y`): the pointer is over the pane.
  func noteSwipeGuardPointer(x: Int, y: Int) {
    swipePointer.isOver = true
    swipePointer.pane = (x, y)
    swipePointer.screen = NSEvent.mouseLocation
  }

  /// A trackpad event from the system-wide monitor: a gesture that begins while the pause is asked for holds it until
  /// the gesture and its momentum end.
  func noteSwipeGesture(_ event: NativeScrollEvent, at t: Double) {
    swipePointer.scope.gesture.note(
      phase: event.phase, momentum: event.momentum, paused: swipePointer.requested == true, at: t)
  }

  /// Once a frame: the pointer has left once the system pointer is outside the pane, placed on screen by the latest
  /// report (`pointerInsidePane`, as the bar's and the links' hover use); then, or with another app in front, the pause
  /// ends at once. Over the pane it is wanted only near a diagram or a code block that scrolls sideways, or while the
  /// diagram viewer is open (`SwipeScope`), looked at again each frame, so a page that scrolls, reloads or is laid out
  /// again under a still pointer counts too. While it is wanted, its lease is renewed.
  func stepSwipeGuard(at t: Double) {
    let mouse = NSEvent.mouseLocation
    if swipePointer.isOver {
      let pane = geometry?.pane
      swipePointer.isOver =
        pane.map {
          pointerInsidePane(
            at: mouse, reportedScreen: swipePointer.screen, reportedPane: swipePointer.pane,
            paneWidthPx: $0.widthPx, paneHeightPx: $0.heightPx, scale: scale)
        } ?? false
    }
    let inPane = swipePointer.isOver && rexIsFrontmost
    // About half a text row around each target, so the switch is under way before the pointer gets there.
    let margin = Double(geometry?.cellHeightPx ?? 0) / 2
    let pointer = inPane ? swipePagePoint(at: mouse) : nil
    let targets = pointer.flatMap { activePage?.swipeTargetRects(fromY: $0.y - margin, toY: $0.y + margin) } ?? []
    let wanted = swipePointer.scope.wanted(
      inPane: inPane, pointer: pointer, targets: targets, marginPx: margin, viewerOpen: diagramViewer != nil,
      blockMoving: diagramGrab != nil || sideways.map { $0.motion.isAnimating || $0.motion.stretch != 0 } == true,
      at: t)
    guard
      let ask = swipeGuardRequest(
        wanted: wanted, requested: swipePointer.requested, requestedAt: swipePointer.requestedAt, now: t)
    else { return }
    swipePointer.requested = ask
    swipePointer.requestedAt = t
    swipeGuard.request(inside: ask)
  }

  /// The shown page's point under the system pointer, at `mouse` on screen, placed in the pane by the latest report;
  /// nil over the bar or the find panel, and while no page shows.
  private func swipePagePoint(at mouse: CGPoint) -> CGPoint? {
    guard isShowingPage,
      let (x, y) = panePosition(
        at: mouse, reportedScreen: swipePointer.screen, reportedPane: swipePointer.pane, scale: scale)
    else { return nil }
    let paneX = Int(x.rounded(.down)), paneY = Int(y.rounded(.down))
    guard findPanelLayout?.target(atX: paneX, y: paneY) == nil, let point = pagePoint(x: paneX, y: paneY) else {
      return nil
    }
    return CGPoint(x: point.x, y: point.y)
  }
}
