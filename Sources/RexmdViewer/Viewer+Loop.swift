import AppKit
import Foundation
import RexmdScroll
import RexmdTerminal

/// The frame loop's state: its timer and rate, and what keeps it at full rate.
struct FrameLoop {
  var timer: (any DispatchSourceTimer)?
  /// The rate the timer runs at, decided at the end of the latest frame.
  var rate = LoopRate.frames
  /// When the latest input came in, and until when frames were asked for (`needFrames(until:)`).
  var lastInputAt = -Double.infinity
  var framesUntil = -Double.infinity
  /// A frame was asked for (`wake`) since the latest frame started: the next one runs at full rate.
  var frameRequested = false
  var isTicking = false
  var isWakeQueued = false
  /// Runs `wake` on pointer motion anywhere while the pointer is over the pane, so its leaving is seen at once.
  var motionMonitor: Any?
  /// Runs `wake` when a modifier key changes; once it has reported one, Cmd needs no reading every frame.
  var modifierMonitor: Any?
  var modifiersAreReported = false
  /// SIGWINCH: a new pane size.
  var resizeSource: (any DispatchSourceSignal)?
}

/// The frame loop: a timer on the main queue whose rate follows what the viewer is doing (`loopRate`). Frames run every
/// 8 ms while anything moves, works, or was touched in the last half second; a few times a second while the pointer
/// rests over the pane; once a second otherwise, for the theme's and the display scale's checks.
///
/// Whatever changes the viewer's state outside a frame (input, a gesture, a file change, a highlight, image or diagram
/// that finished, a picture made off the main thread, a new pane size) calls `wake`, which runs a frame at once when the
/// loop is resting; the frame then decides the rate. A feature that animates on its own for a known time can call
/// `needFrames(until:)`; one that animates until some state ends should make that state part of `loopDemand(at:)`.
extension Viewer {
  /// Starts the frame timer, a frame at once, and the sources that wake it.
  func startFrameLoop() {
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
    loop.timer = timer
    schedule(.frames)
    timer.resume()
    // A new pane size is read by the next frame: Rex sends SIGWINCH with it.
    signal(SIGWINCH, SIG_IGN)
    let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
    resize.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.wake() } }
    resize.resume()
    loop.resizeSource = resize
    // Rex sends nothing for Cmd pressed alone: a global monitor reports it when it can (it needs no permission for
    // modifier changes), so a Cmd hint lights up without Cmd being read every frame.
    loop.modifierMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.loop.modifiersAreReported = true
        if self.isPointerOverPane { self.wake() }
      }
    }
  }

  /// Something changed outside a frame: runs one soon, at once when the loop is resting. During a frame it only keeps
  /// the next frame at full rate. Safe to call from anywhere on the main thread: the frame runs after the caller returns.
  func wake() {
    loop.frameRequested = true
    guard !loop.isTicking, !loop.isWakeQueued else { return }
    loop.isWakeQueued = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.loop.isWakeQueued = false
        self.frameNow()
      }
    }
  }

  /// Something animates until `t` with nothing else in the viewer's state saying so: frames run at full rate until then.
  func needFrames(until t: Double) {
    loop.framesUntil = max(loop.framesUntil, t)
    wake()
  }

  /// Input came in at `t` (keys, clicks, pointer motion, a gesture that moved something): frames run at full rate for
  /// `LoopRate.afterInputSeconds`.
  func noteInput(at t: Double) {
    loop.lastInputAt = max(loop.lastInputAt, t)
  }

  /// Runs a frame now, from a handler of its own (not within a frame or a caller's half-made change); at full rate,
  /// only when the timer's next frame is not due within its period anyway.
  func frameNow() {
    guard !loop.isTicking else { return }
    guard loop.rate != .frames || framesAfterInput(now: monotonicSeconds(), lastFrameAt: lastTickAt) else {
      loop.frameRequested = true
      return
    }
    tick()
  }

  /// A frame starts: what was asked for before it, it does.
  func beginFrame() {
    loop.isTicking = true
    loop.frameRequested = false
  }

  /// A frame at `t` ended, with `workLeft` for the next frames that only `Viewer.swift` sees: sets the loop's rate.
  func endFrame(at t: Double, workLeft: Bool, isPainted: Bool, paneSizeMissingSince: Double?) {
    var demand = loopDemand(at: t)
    demand.isPainted = isPainted
    demand.awaitsPaneSizeSince = paneSizeMissingSince
    demand.hasWork = demand.hasWork || workLeft || loop.frameRequested
    let rate = loopRate(for: demand, at: monotonicSeconds())
    if rate != loop.rate { schedule(rate) }
    followPointerMotion(demand.pointerOverPane)
    // The scroll monitor listens only while this pane can be scrolled: Rex in front, or the pointer over the pane. The
    // app in front changing and the pointer's reports wake the loop, so it goes in before a gesture's next event.
    monitor?.follow(rexIsFrontmost: rexIsFrontmost, pointerOverPane: demand.pointerOverPane, at: t)
    loop.isTicking = false
  }

  private func schedule(_ rate: LoopRate) {
    loop.rate = rate
    let interval = DispatchTimeInterval.microseconds(Int(rate.interval * 1_000_000))
    loop.timer?.schedule(
      deadline: .now() + interval, repeating: interval, leeway: .microseconds(Int(rate.leeway * 1_000_000)))
  }

  /// What the loop's rate depends on in the viewer's state, but for what only `Viewer.swift` sees (`endFrame`).
  func loopDemand(at t: Double) -> LoopDemand {
    var demand = LoopDemand()
    demand.lastInputAt = loop.lastInputAt
    demand.framesUntil = loop.framesUntil
    demand.pointerOverPane = isPointerOverPane
    let commandHint = barPointer.hover == .path || (links.hovered != nil && links.needsCommand)
    demand.watchesCommandKey = commandHint && !loop.modifiersAreReported
    demand.isMoving = movingParts(at: t).contains(true)
    demand.hasWork = pendingWork.contains(true)
    return demand
  }

  /// What moves on its own, frame by frame: while any of these holds, frames run every 8 ms. A feature that animates
  /// adds its own line here (or calls `needFrames(until:)` for an animation of known length).
  private func movingParts(at t: Double) -> [Bool] {
    [
      scroll.isAnimating,  // a spring, momentum's spring back, the rubber band
      scrollbar.opacityStep(at: t) > 0,  // the scrollbar showing or fading
      codeScroll.indicatorPage != nil,  // a code block's sideways indicator fading
      barStatus(at: t) != nil,  // a note in the bar (`Copied`, a zoom level, `Copying…`)
      codeCopy.copied.map { t - $0.at < CodeCopyButton.copiedSeconds } ?? false,  // a copy button's check mark
      selecting.drag != nil,  // a selection drag, which scrolls with the pointer past the page area's edge
      blockSlide != nil,  // a code block or diagram sliding sideways as a picture of its own
      diagramGrab != nil,  // a diagram held by the mouse
      // A block's sideways motion: a wheel step easing, a stretch past an end springing back, a bounce, a coast.
      sideways?.motion.isAnimating ?? false,
      diagramViewerNeedsFrames,
    ]
  }

  /// Work left for the next frames: while any of these holds, frames run every 8 ms. A feature with work spread over
  /// frames adds its own line here.
  private var pendingWork: [Bool] {
    [
      incoming != nil,  // pages for a new theme, text or zoom being laid out
      pendingTheme != nil,  // a new theme waiting for the rest of its colours
      readerPlace.isPending,  // the reader's place waiting for layout
      selecting.pendingCopy != nil,  // a copy waiting for the rest of the document to be built
      findNeedsFrames,
      pageLayoutNeedsFrames,
      // A diagram on the shown page still being drawn or read from disk; its arrival wakes the loop too
      // (`diagramsReady`).
      activePage.map { !$0.pendingDiagramRects().isEmpty } ?? false,
    ]
  }

  /// The pointer is over the pane, as far as the viewer knows: the swipe guard follows it from the terminal's reports,
  /// or something shows hovered.
  var isPointerOverPane: Bool {
    swipePointer.isOver || barPointer.hover != nil || barPointer.panel != nil || links.hovered != nil
      || codeCopy.block != nil || diagramViewer?.hover != nil
  }

  /// The diagram viewer's picture moves, a drag holds it, or a picture is being made or waits to be asked for.
  private var diagramViewerNeedsFrames: Bool {
    guard let state = diagramViewer else { return false }
    let needsDrawing = state.shown.map { $0.zoom == state.wantedZoom && !$0.isSharp } ?? false
    let asked =
      state.asked.map { $0.zoom == state.wantedZoom && $0.theme == theme && $0.source == state.source } ?? false
    return state.viewport.isAnimating || state.dragFrom != nil || state.isMaking || state.shown == nil
      || (needsDrawing && !asked)
  }

  /// A search on the shown page still has text to search, a match to choose, or a match to scroll to.
  private var findNeedsFrames: Bool {
    guard find.isActive, let page = activePage else { return false }
    return find.page !== page || !page.isFindComplete || find.anchor != nil || find.pendingReveal != nil
  }

  /// The shown page, or the other mode's page once built, is still being laid out.
  private var pageLayoutNeedsFrames: Bool {
    guard isShowingPage, let page = activePage else { return false }
    let other = pages[1 - mode.pageIndex]
    return !page.isLayoutComplete || (other.map { !$0.isLayoutComplete } ?? false)
  }

  /// While the pointer is over the pane, any pointer motion on the system runs a frame, so its leaving the pane (which
  /// the terminal does not report) is seen at once; the monitor goes once it has left.
  private func followPointerMotion(_ isOver: Bool) {
    if isOver, loop.motionMonitor == nil {
      loop.motionMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
        MainActor.assumeIsolated { self?.wake() }
      }
    } else if !isOver, let monitor = loop.motionMonitor {
      NSEvent.removeMonitor(monitor)
      loop.motionMonitor = nil
    }
  }
}

/// Whether `event` is the reader's input (a key, a click, pointer motion, a wheel tick), as opposed to a terminal's
/// reply.
func isReaderInput(_ event: InputEvent) -> Bool {
  switch event {
  case .key, .mouse: true
  case .graphicsReply, .color, .appearanceChanged: false
  }
}

/// Whether `event` needs a frame at once: input, or a graphics reply that says an image was lost. A colour answer needs
/// one only when it completes a new theme (`Viewer.pendingTheme`), and a light/dark report is acted on by the next
/// colour query.
func wantsFrame(_ event: InputEvent) -> Bool {
  switch event {
  case .key, .mouse: true
  case .graphicsReply(_, let ok, _): !ok
  case .color, .appearanceChanged: false
  }
}
