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
  guard let reportedScreen, let reportedPane, scale > 0 else { return false }
  let left = reportedScreen.x - Double(reportedPane.x) / scale
  let top = reportedScreen.y + Double(reportedPane.y) / scale
  let x = (screen.x - left) * scale, y = (top - screen.y) * scale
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
  /// wide code block that is clearly sideways scrolls that block instead (`SidewaysGesture`).
  func receiveNative(_ event: NativeScrollEvent, at t: Double) -> Double {
    let canGoSideways =
      codeScroll.gesture.needsSidewaysTarget(phase: event.phase, momentum: event.momentum)
      && codeBlockUnderPointer() != nil
    let routed = codeScroll.gesture.route(
      deltaXPx: event.deltaXPx, deltaYPx: event.deltaPx, phase: event.phase, momentum: event.momentum,
      canGoSideways: canGoSideways, at: t)
    if routed.horizontal != 0, let (page, block) = codeBlockUnderPointer(requireClaim: true) {
      diagramFling = nil
      scrollCode(block, on: page, byPx: routed.horizontal, at: t)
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
    scrollCode(block, on: page, byPx: sideways * sidewaysTickPx(cellWidthPx: geometry.cellWidthPx), at: t)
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

  /// Scrolls `block` on `page` sideways, redraws its tiles (or, for a diagram, slides its picture: `slideDiagram`) and
  /// shows its indicator.
  func scrollCode(_ block: Int, on page: Page, byPx delta: Double, at t: Double) {
    if let index = pages.firstIndex(where: { $0 === page }) {
      let rects = page.scrollCodeBlock(block, byPx: delta)
      if page.isDiagram(block) {
        slideDiagram(block, on: page, changed: rects, pageIndex: index, at: t)
      } else {
        invalidate(rects, pageIndex: index)
      }
    }
    showCodeIndicatorAfterScroll(of: block, on: page, at: t)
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
