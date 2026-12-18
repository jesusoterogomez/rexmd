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

extension Viewer {
  /// The slop within which a press and release is a click: a link's, a diagram's.
  var clickSlopPx: Int { max(2, Int((3 * scale).rounded())) }

  /// Whether block `block` of `page` is held by a drag, or its sideways motion is moving or stretched (a coast, a
  /// bounce, a spring back, a wheel ease), which keeps its slide going.
  func isBlockMoving(_ block: Int, on page: Page) -> Bool {
    let isHeld = diagramGrab.map { $0.page === page && $0.block == block } ?? false
    return isHeld || isSidewaysMoving(block, on: page)
  }

  /// Once a frame, before drawing: ends a drag whose release the terminal did not report, and moves the block moved
  /// sideways last on (`stepSidewaysMotion`).
  func stepDiagramGrab(at t: Double) {
    if let grab = diagramGrab, grab.buttonSeenDown, NSEvent.pressedMouseButtons & 1 == 0 {
      diagramGrab = nil
      diagramPress = nil
      setPointer(text: barPointer.overPage)
      if let page = grab.page { moveSideways(grab.block, on: page, at: t) { $0.release(velocityPx: 0, at: t) } }
    }
    stepSidewaysMotion(at: t)
  }

  /// A press with no Shift at (`x`, `y`) in the page area: on a diagram wider than its column it starts a drag that moves
  /// the diagram sideways instead of selecting (a release without a drag still opens the diagram viewer). Returns
  /// whether it did. The drag takes the diagram from where it shows, a stretch past an end included.
  func beginDiagramGrab(x: Int, y: Int, shift: Bool, at t: Double) -> Bool {
    diagramGrab = nil
    guard !shift, mode == .preview, let page = activePage, let point = pagePoint(x: x, y: y),
      let block = page.diagramBlock(atX: point.x, y: point.y), page.isWideDiagram(block)
    else { return false }
    let start = sidewaysMotion(of: block, on: page).unstretchedOffset
    diagramGrab = DiagramGrab(
      page: page, block: block, drag: SidewaysDrag(x: x, y: y, offsetPx: start, slopPx: clickSlopPx, at: t),
      buttonSeenDown: NSEvent.pressedMouseButtons & 1 != 0)
    setPointer(text: barPointer.overPage)
    return true
  }

  /// A motion report while a diagram is held: past the slop it moves the diagram with the pointer, sideways only, and
  /// is no longer a click; past an end it stretches. Returns whether a diagram is held.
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
      moveSideways(grab.block, on: page, at: t) { $0.hold(atPx: target) }
    }
    return true
  }

  /// The button came up: a stretch springs back; a drag that was still moving coasts on, bouncing at an end.
  func releaseDiagramGrab(at t: Double) {
    guard let grab = diagramGrab else { return }
    diagramGrab = nil
    if let page = grab.page, page === activePage, grab.drag.isDragging {
      let velocity = grab.drag.releaseVelocity(at: t)
      moveSideways(grab.block, on: page, at: t) { $0.release(velocityPx: velocity, at: t) }
    }
    setPointer(text: barPointer.overPage)
  }
}
