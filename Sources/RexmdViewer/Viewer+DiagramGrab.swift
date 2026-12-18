import AppKit
import RexmdLayout
import RexmdScroll

/// A mouse drag on a wide diagram, from its press: a click until it moves past the slop, then it moves the diagram.
/// Only diagrams pan with a drag: a drag in code selects text.
struct DiagramGrab {
  weak var page: Page?
  let block: Int
  var drag: SidewaysDrag
  /// Whether the system had the button down at the press: only then does its being up end the drag (a release outside
  /// the pane, which the terminal does not report).
  let buttonSeenDown: Bool
}

/// A wide diagram coasting after a drag's release.
struct DiagramFlingState {
  weak var page: Page?
  let block: Int
  var fling: SidewaysFling
}

extension Viewer {
  /// The slop within which a press and release is a click: a link's, a diagram's.
  var clickSlopPx: Int { max(2, Int((3 * scale).rounded())) }

  /// Whether diagram `block` of `page` is held by a drag or coasting after one, which keeps its slide going.
  func isDiagramMoving(_ block: Int, on page: Page) -> Bool {
    let isHeld = diagramGrab.map { $0.page === page && $0.block == block } ?? false
    let isFlung = diagramFling.map { $0.page === page && $0.block == block } ?? false
    return isHeld || isFlung
  }

  /// Once a frame, before drawing: moves a fling on, and ends a drag whose release the terminal did not report.
  func stepDiagramGrab(at t: Double) {
    if let grab = diagramGrab, grab.buttonSeenDown, NSEvent.pressedMouseButtons & 1 == 0 {
      diagramGrab = nil
      diagramPress = nil
      setPointer(text: barPointer.overPage)
    }
    stepDiagramFling(at: t)
  }

  /// A press with no Shift at (`x`, `y`) in the page area: on a diagram wider than its column it starts a drag that moves
  /// the diagram sideways instead of selecting (a release without a drag still opens the diagram viewer). Returns
  /// whether it did. Any press stops a fling.
  func beginDiagramGrab(x: Int, y: Int, shift: Bool, at t: Double) -> Bool {
    diagramFling = nil
    diagramGrab = nil
    guard !shift, mode == .preview, let page = activePage, let point = pagePoint(x: x, y: y),
      let block = page.diagramBlock(atX: point.x, y: point.y), page.isWideDiagram(block)
    else { return false }
    diagramGrab = DiagramGrab(
      page: page, block: block,
      drag: SidewaysDrag(x: x, y: y, offsetPx: page.codeBlockOffsetPx(block), slopPx: clickSlopPx, at: t),
      buttonSeenDown: NSEvent.pressedMouseButtons & 1 != 0)
    setPointer(text: barPointer.overPage)
    return true
  }

  /// A motion report while a diagram is held: past the slop it moves the diagram with the pointer, sideways only, and
  /// is no longer a click. Returns whether a diagram is held.
  func moveDiagramGrab(x: Int, y: Int, at t: Double) -> Bool {
    guard var grab = diagramGrab else { return false }
    guard let page = grab.page, page === activePage else {
      diagramGrab = nil
      setPointer(text: barPointer.overPage)
      return false
    }
    let target = grab.drag.move(x: x, y: y, at: t)
    diagramGrab = grab
    if let target {
      diagramPress = nil
      scrollCode(grab.block, on: page, byPx: target - page.codeBlockOffsetPx(grab.block), at: t)
    }
    return true
  }

  /// The button came up: a drag that was still moving flings the diagram on.
  func releaseDiagramGrab(at t: Double) {
    guard let grab = diagramGrab else { return }
    diagramGrab = nil
    let fling = SidewaysFling(velocityPx: grab.drag.releaseVelocity(at: t), at: t)
    if !fling.isDone, let page = grab.page, page === activePage {
      diagramFling = DiagramFlingState(page: page, block: grab.block, fling: fling)
    }
    setPointer(text: barPointer.overPage)
  }

  /// Moves a fling on to `t`; it stops at the diagram's edge, or when it has slowed down.
  private func stepDiagramFling(at t: Double) {
    guard var state = diagramFling else { return }
    guard let page = state.page, page === activePage, page.isWideDiagram(state.block), !state.fling.isDone else {
      diagramFling = nil
      return
    }
    let delta = state.fling.step(to: t)
    let before = page.codeBlockOffsetPx(state.block)
    if delta != 0 { scrollCode(state.block, on: page, byPx: delta, at: t) }
    let stuck = abs(delta) >= 1 && page.codeBlockOffsetPx(state.block) == before
    diagramFling = stuck || state.fling.isDone ? nil : state
  }
}
