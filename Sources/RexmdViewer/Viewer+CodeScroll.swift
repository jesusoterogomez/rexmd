import AppKit
import RexmdLayout
import RexmdScroll
import RexmdTerminal

/// Scrolling wide code blocks sideways: which gestures go sideways, where the pointer is, and the indicator's fade.
struct CodeScrollTracker {
  /// Splits trackpad gestures between the page and a block, and tells claiming ticks from plain ones.
  var gesture = SidewaysGesture(decisionDistancePx: CodeScrollTracker.decisionDistancePx)
  /// The pointer's pane position at the terminal's latest report of it (motion, click or wheel tick), and the system
  /// pointer's place on screen then. The terminal reports nothing once the pointer leaves the pane.
  var pointer: (x: Int, y: Int)?
  var pointerScreen: CGPoint?
  /// The block whose indicator shows, on which page, and its fade.
  weak var indicatorPage: Page?
  var indicatorBlock: Int?
  var fade = FadeTimer()
  /// Offsets of code blocks, by their code, carried from pages that were replaced, for the next preview page made.
  var carried: [String: Double] = [:]
  /// Whether the pointer is over a diagram wider than its column, which a drag moves (the open hand shows).
  var overWideDiagram = false

  /// How far a gesture over a wide block moves before it is taken as sideways or vertical: 4 pt at scale 2.
  static let decisionDistancePx = 8.0
}

/// The block moved sideways last, and its motion (`SidewaysMotion`): the page draws it at the motion's offset, and its
/// sliding picture shows the stretch past an end.
struct SidewaysMotionState {
  weak var page: Page?
  let block: Int
  var motion: SidewaysMotion
}

/// Whether the system pointer, now at `screen`, is where it was at the terminal's latest report (`reported`), within
/// 2 pt: then it is still over the pane, since the terminal would have reported any move over it.
public func pointerStayed(at screen: CGPoint, since reported: CGPoint?) -> Bool {
  guard let reported else { return false }
  return abs(screen.x - reported.x) <= 2 && abs(screen.y - reported.y) <= 2
}

/// Whether the system pointer, now at `screen` (points, origin at the bottom left), is still over the pane. The
/// terminal's latest report placed it: the pointer was at pane pixel `reportedPane` when the system had it at
/// `reportedScreen`, which puts the pane's top-left corner on screen; the pane is `paneWidthPx` by `paneHeightPx` at
/// `scale` pixels per point. A pointer moving faster than the terminal reports it stays inside, so hover effects do
/// not drop out between reports; it is outside only once it has left the pane's rectangle.
public func pointerInsidePane(
  at screen: CGPoint, reportedScreen: CGPoint?, reportedPane: (x: Int, y: Int)?, paneWidthPx: Int, paneHeightPx: Int,
  scale: Double
) -> Bool {
  guard let (x, y) = panePosition(at: screen, reportedScreen: reportedScreen, reportedPane: reportedPane, scale: scale)
  else { return false }
  return x >= 0 && y >= 0 && x < Double(paneWidthPx) && y < Double(paneHeightPx)
}

/// How far a plain sideways wheel tick (or Shift with the wheel) scrolls a code block: three terminal columns.
public func sidewaysTickPx(cellWidthPx: Int) -> Double { Double(3 * max(1, cellWidthPx)) }

extension Viewer {
  /// The terminal reported the pointer at pane position (`x`, `y`).
  func noteCodePointer(x: Int, y: Int) {
    codeScroll.pointer = (x, y)
    codeScroll.pointerScreen = NSEvent.mouseLocation
  }

  /// Whether the system pointer is still over the pane, placed on screen by the terminal's latest report of it.
  func pointerStillOverPane() -> Bool {
    guard let pane = geometry?.pane else { return false }
    return pointerInsidePane(
      at: NSEvent.mouseLocation, reportedScreen: codeScroll.pointerScreen, reportedPane: codeScroll.pointer,
      paneWidthPx: pane.widthPx, paneHeightPx: pane.heightPx, scale: scale)
  }

  /// A precise trackpad event: its vertical part scrolls the page through the scroll model, as before; a gesture over a
  /// wide code block that is clearly sideways moves that block's motion instead (`SidewaysGesture`, `SidewaysMotion`):
  /// one to one with the fingers and the system's momentum, stretching past an end. Every event of a sideways gesture
  /// reaches the motion, even one that moves nothing, so the fingers lifting spring a stretch back.
  func receiveNative(_ event: NativeScrollEvent, at t: Double) -> Double {
    let canGoSideways =
      codeScroll.gesture.needsSidewaysTarget(phase: event.phase, momentum: event.momentum)
      && codeBlockUnderPointer() != nil
    let routed = codeScroll.gesture.route(
      deltaXPx: event.deltaXPx, deltaYPx: event.deltaPx, phase: event.phase, momentum: event.momentum,
      canGoSideways: canGoSideways, at: t)
    if codeScroll.gesture.routesSideways {
      let move = { (motion: inout SidewaysMotion) in
        motion.nativeScroll(deltaPx: routed.horizontal, phase: event.phase, momentum: event.momentum, at: t)
      }
      if let (page, block) = codeBlockUnderPointer(requireClaim: true) {
        moveSideways(block, on: page, at: t, move)
      } else if let state = sideways, let page = state.page {
        // The pointer is no longer known to be over the block: the phases still go to it, but no distance.
        moveSideways(state.block, on: page, at: t) {
          $0.nativeScroll(deltaPx: 0, phase: event.phase, momentum: event.momentum, at: t)
        }
      }
    }
    return routed.vertical
  }

  /// A wheel tick from the terminal at pane position (`x`, `y`). A tick during a trackpad gesture says the gesture is
  /// over this pane. A plain sideways tick, or a plain up or down tick with Shift, over a wide code block scrolls that
  /// block. Returns true when the tick is done with: every sideways tick (none scrolls the page) and a Shift tick that
  /// scrolled a block; false leaves an up or down tick to the page.
  func codeWheelTick(_ kind: MouseKind, x: Int, y: Int, shift: Bool, at t: Double) -> Bool {
    noteCodePointer(x: x, y: y)
    let isPlain = codeScroll.gesture.tick(at: t)
    let sideways: Double
    switch kind {
    case .wheelLeft: sideways = -1
    case .wheelRight: sideways = 1
    case .wheelUp where shift: sideways = -1
    case .wheelDown where shift: sideways = 1
    default: return false
    }
    let isHorizontal = kind == .wheelLeft || kind == .wheelRight
    guard isPlain, let geometry, let (page, block) = codeBlock(atPaneX: x, y: y) else { return isHorizontal }
    let step = sideways * sidewaysTickPx(cellWidthPx: geometry.cellWidthPx)
    moveSideways(block, on: page, at: t) { $0.wheel(byPx: step, at: t) }
    return true
  }

  /// The wide code block under the pointer's last reported place, while the pointer is still there (or, with
  /// `requireClaim`, while a terminal tick has claimed the gesture).
  private func codeBlockUnderPointer(requireClaim: Bool = false) -> (Page, Int)? {
    guard let pointer = codeScroll.pointer else { return nil }
    let stayed = pointerStayed(at: NSEvent.mouseLocation, since: codeScroll.pointerScreen)
    guard stayed || (requireClaim && codeScroll.gesture.isClaimed) else { return nil }
    return codeBlock(atPaneX: pointer.x, y: pointer.y)
  }

  /// The shown page's wide code block at pane position (`x`, `y`) in the page area.
  private func codeBlock(atPaneX x: Int, y: Int) -> (Page, Int)? {
    guard isShowingPage, let page = activePage, let point = pagePoint(x: x, y: y),
      let block = page.scrollableCodeBlock(atX: point.x, y: point.y)
    else { return nil }
    return (page, block)
  }

  // MARK: Motion

  /// Block `block` of `page`'s sideways motion: the one under way when it is this block's and still has the block where
  /// the page draws it; otherwise a new one, at rest at the block's offset.
  func sidewaysMotion(of block: Int, on page: Page) -> SidewaysMotion {
    let range = page.codeBlockRangePx(block)
    if let state = sideways, state.page === page, state.block == block, state.motion.rangePx == range,
      state.motion.offset.rounded() == page.codeBlockOffsetPx(block)
    {
      return state.motion
    }
    return SidewaysMotion(
      offsetPx: page.codeBlockOffsetPx(block), rangePx: range, limitPx: sidewaysLimitPx(scale: scale))
  }

  /// Applies `change` to block `block` of `page`'s motion, which becomes the one under way, and shows the block where it
  /// has it.
  func moveSideways(_ block: Int, on page: Page, at t: Double, _ change: (inout SidewaysMotion) -> Void) {
    var motion = sidewaysMotion(of: block, on: page)
    change(&motion)
    let before = sideways.flatMap { $0.page === page && $0.block == block ? $0.motion : nil }
    sideways = SidewaysMotionState(page: page, block: block, motion: motion)
    showSideways(changedFrom: before, at: t)
  }

  /// Once a frame, before drawing: moves the block's spring, bounce, ease or coast on. A motion whose block is no
  /// longer shown in preview is let go, its stretch with it.
  func stepSidewaysMotion(at t: Double) {
    guard var state = sideways else { return }
    guard let page = state.page, page === activePage, mode == .preview, diagramViewer == nil else {
      sideways = nil
      return
    }
    guard state.motion.isAnimating else { return }
    let before = state.motion
    _ = state.motion.step(to: t)
    sideways = state
    showSideways(changedFrom: before, at: t)
  }

  /// The block's offset follows its motion, through its sliding picture (`slideBlock`), placed further along by its
  /// stretch; a move or a stretch shows its indicator. `before` is the motion as it was, nil for a new one.
  private func showSideways(changedFrom before: SidewaysMotion?, at t: Double) {
    guard let state = sideways, let page = state.page, let index = pages.firstIndex(where: { $0 === page }) else {
      sideways = nil
      return
    }
    let block = state.block, motion = state.motion
    let rects = page.setCodeBlockOffset(block, toPx: motion.offset)
    let stretchMoved = (before?.stretch ?? 0).rounded() != motion.stretch.rounded()
    guard !rects.isEmpty || stretchMoved else { return }
    slideBlock(block, on: page, changed: rects, pageIndex: index, at: t)
    showCodeIndicatorAfterScroll(of: block, on: page, at: t)
  }

  /// Whether block `block` of `page` is stretched past an end, or its motion is moving it.
  func isSidewaysMoving(_ block: Int, on page: Page) -> Bool {
    guard let state = sideways, state.page === page, state.block == block else { return false }
    return state.motion.isAnimating || state.motion.stretch != 0
  }

  /// How far block `block` of `page` shows past an end, in pixels: where its sliding picture goes beyond its offset.
  func sidewaysStretch(of block: Int, on page: Page) -> Double {
    guard let state = sideways, state.page === page, state.block == block else { return 0 }
    return state.motion.stretch
  }

  /// `block` of `page` was scrolled sideways: shows its indicator, fading, and counts as input.
  func showCodeIndicatorAfterScroll(of block: Int, on page: Page, at t: Double) {
    if let shownOn = codeScroll.indicatorPage, shownOn !== page { hideCodeIndicator(on: shownOn) }
    codeScroll.indicatorPage = page
    codeScroll.indicatorBlock = block
    codeScroll.fade.show(at: t)
    noteCodeInput()
  }

  /// Steps the shown indicator's fade, redrawing it when its step changes. Called once a frame, before drawing.
  func stepCodeIndicator(at t: Double) {
    guard let page = codeScroll.indicatorPage, let block = codeScroll.indicatorBlock else { return }
    let step = page === activePage ? codeScroll.fade.opacityStep(at: t) : 0
    guard step > 0 else {
      hideCodeIndicator(on: page)
      return
    }
    if let index = pages.firstIndex(where: { $0 === page }) {
      invalidateCode(page.showCodeIndicator(block, step: step), block: block, on: page, pageIndex: index)
    }
  }

  private func hideCodeIndicator(on page: Page) {
    let block = codeScroll.indicatorBlock
    let rects = page.showCodeIndicator(nil, step: 0)
    if let index = pages.firstIndex(where: { $0 === page }) {
      if let block { invalidateCode(rects, block: block, on: page, pageIndex: index) } else { invalidate(rects, pageIndex: index) }
    }
    codeScroll.indicatorPage = nil
    codeScroll.indicatorBlock = nil
  }

  /// Keeps the preview page's code offsets before the pages are replaced (a new width, zoom, theme or text of the same
  /// file). With no preview page made since the last replacement, the offsets carried then stay.
  func keepCodeOffsets() {
    if let preview = pages[ViewMode.preview.pageIndex] { codeScroll.carried = preview.codeScrollPositions }
  }

  /// Gives `page`, a preview page just made or swapped in, the code offsets kept from the page it replaces.
  func giveCodeOffsets(to page: Page?) {
    guard let page, page.kind == .preview, !codeScroll.carried.isEmpty else { return }
    page.restoreCodeScrollPositions(codeScroll.carried)
    codeScroll.carried = [:]
  }
}
