import AppKit
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// A wide diagram sliding sideways, shown as a picture of its own over the page's tiles.
///
/// Sideways scrolling redraws a block's tiles, which are 512 px bands as wide as the page, and hands them to the terminal
/// again; for a diagram, often several of them tall, that is several full tiles for every step. So once a wide diagram
/// starts moving, its whole picture is made once, off the main thread, straight into shared memory
/// (`Page.diagramSlideSource`, `ChromeRenderer.diagramSlide`), and placed over its box: each step only places it again
/// from another x. Its indicator goes over it as a small image too. The tiles under it are left as they were; once it
/// rests (no drag or fling, and its indicator has faded) they are drawn again at the new offset, and the picture goes
/// in the same update as the new tiles.
struct DiagramSlideState {
  weak var page: Page?
  let block: Int
  /// The picture's left edge on the page with the diagram unscrolled.
  let frameMinX: CGFloat
  /// Which slide this is, so a picture finished for one already gone is thrown away.
  let job: Int
  /// The picture the terminal holds, once made.
  var imageID: UInt32?
  /// Whether the tiles under the picture show something older (another offset, another indicator step).
  var tilesBehind = false
  /// It rests: it goes once the tiles under it are drawn again.
  var isEnding = false
}

/// A mouse drag on a wide diagram, from its press: a click until it moves past the slop, then it moves the diagram.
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

/// Where image `id` goes so that it shows page rect `rect`, from x `sourceX` of the image (its top row at the rect's
/// top), with the page drawn from `pageOffsetPx` in a view `viewHeightPx` tall starting `viewTopPx` down the pane: cut
/// to the view's rows. Pages are as wide as the pane, so a page x is a pane x. Nil when none of it shows.
func pagePlacement(
  id: UInt32, rect: CGRect, sourceX: Int, pageOffsetPx: Int, viewTopPx: Int, viewHeightPx: Int
) -> FrameImage? {
  let top = viewTopPx + Int(rect.minY) - pageOffsetPx, height = Int(rect.height)
  let shownTop = max(top, viewTopPx), shownBottom = min(top + height, viewTopPx + viewHeightPx)
  guard shownBottom > shownTop, rect.width >= 1 else { return nil }
  return FrameImage(
    id: id, sourceX: sourceX, sourceY: shownTop - top, widthPx: Int(rect.width), heightPx: shownBottom - shownTop,
    x: Int(rect.minX), y: shownTop)
}

extension Viewer {
  // MARK: Sliding

  /// Diagram `block` of `page` (page `pageIndex`) moved sideways, changing `rects`: while its slide shows, only the
  /// slide moves; otherwise its tiles are drawn again, and a slide is started for the next steps.
  func slideDiagram(_ block: Int, on page: Page, changed rects: [CGRect], pageIndex: Int, at t: Double) {
    if var slide = diagramSlide, slide.page === page, slide.block == block {
      slide.isEnding = false
      if slide.imageID != nil {
        if !rects.isEmpty { slide.tilesBehind = true }
        diagramSlide = slide
        return
      }
      diagramSlide = slide
      invalidate(rects, pageIndex: pageIndex)
      return
    }
    invalidate(rects, pageIndex: pageIndex)
    dropDiagramSlide()
    guard mayMakeChrome(.diagramSlide, at: t), let source = page.diagramSlideSource(block) else { return }
    diagramSlideJobs += 1
    let job = diagramSlideJobs
    diagramSlide = DiagramSlideState(page: page, block: block, frameMinX: source.frame.minX, job: job)
    let terminal = terminal
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let name = terminal.share(widthPx: source.widthPx, heightPx: source.heightPx, at: monotonicSeconds()) {
        ChromeRenderer.diagramSlide(source, into: $0)
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.diagramSlide?.job == job else {
            if let name { unlinkSharedTile(name) }
            return
          }
          guard let name else {
            self.diagramSlide = nil
            self.chromeLost(.diagramSlide, at: monotonicSeconds(), reason: "cannot be made")
            return
          }
          let id = self.newImageID()
          self.appendPending(
            Kitty.transmitShared(id: id, width: source.widthPx, height: source.heightPx, shmName: name))
          self.diagramSlide?.imageID = id
        }
      }
    }
  }

  /// Code block `block` of `page` (page `pageIndex`) changed `rects` (its indicator): drawn again, unless the block is
  /// sliding, whose picture covers them until it rests.
  func invalidateCode(_ rects: [CGRect], block: Int, on page: Page, pageIndex: Int) {
    if let slide = diagramSlide, slide.page === page, slide.block == block, slide.imageID != nil {
      if !rects.isEmpty { diagramSlide?.tilesBehind = true }
      return
    }
    invalidate(rects, pageIndex: pageIndex)
  }

  /// Ends the slide at once: its picture goes, and the tiles under it are drawn again.
  func dropDiagramSlide() {
    guard let slide = diagramSlide else { return }
    diagramSlide = nil
    if let id = slide.imageID { appendPending(Kitty.deleteImage(id: id)) }
    if slide.tilesBehind, let page = slide.page, let index = pages.firstIndex(where: { $0 === page }),
      let box = page.codeBlockBox(slide.block)
    {
      invalidate([box], pageIndex: index)
    }
  }

  /// The terminal lost image `id`: when it was the slide's, the slide ends. Returns whether it was.
  func diagramSlideLost(_ id: UInt32) -> Bool {
    guard let slide = diagramSlide, slide.imageID == id else { return false }
    diagramSlide?.imageID = nil
    dropDiagramSlide()
    return true
  }

  /// Once a frame, before drawing: moves a fling on, ends a drag whose release the terminal did not report, and starts
  /// ending a slide that rests, or ends it at once when its page is no longer shown in preview.
  func stepDiagramSlide(at t: Double) {
    if let grab = diagramGrab, grab.buttonSeenDown, NSEvent.pressedMouseButtons & 1 == 0 {
      diagramGrab = nil
      diagramPress = nil
      setPointer(text: barPointer.overPage)
    }
    stepDiagramFling(at: t)
    guard var slide = diagramSlide else { return }
    guard let page = slide.page, page === activePage, mode == .preview, diagramViewer == nil, isShowingPage,
      page.isWideDiagram(slide.block)
    else {
      dropDiagramSlide()
      return
    }
    let isHeld = diagramGrab.map { $0.page === page && $0.block == slide.block } ?? false
    let isFlung = diagramFling.map { $0.page === page && $0.block == slide.block } ?? false
    let indicatorShows =
      codeScroll.indicatorPage === page && codeScroll.indicatorBlock == slide.block
      && codeScroll.fade.opacityStep(at: t) > 0
    if isHeld || isFlung || indicatorShows {
      slide.isEnding = false
    } else if slide.imageID == nil {
      // Still being made and no longer needed: the tiles show it as it is.
      diagramSlide = nil
      return
    } else if !slide.isEnding {
      slide.isEnding = true
      if slide.tilesBehind, let index = pages.firstIndex(where: { $0 === page }), let box = page.codeBlockBox(slide.block) {
        slide.tilesBehind = false
        invalidate([box], pageIndex: index)
      }
    }
    diagramSlide = slide
  }

  /// This frame's placement of the slide, on page `pageIndex` drawn from `offsetPx`; nil when none shows. A slide that
  /// is ending goes once none of the `visible` tiles under it still needs drawing, deleted in this frame's update, which
  /// also holds those tiles.
  func diagramSlideFrameImage(
    pageIndex: Int, offsetPx: Int, visible: Set<TileKey>, needsTile: (TileKey) -> Bool
  ) -> FrameImage? {
    guard let geometry, let slide = diagramSlide, let id = slide.imageID, let page = slide.page,
      page === activePage, let box = page.codeBlockBox(slide.block)
    else { return nil }
    if slide.isEnding {
      let under = TileRasterizer.tileIndexes(intersecting: box).map { TileKey(page: pageIndex, index: $0) }
      if !under.contains(where: { visible.contains($0) && needsTile($0) }) {
        appendPending(Kitty.deleteImage(id: id))
        diagramSlide = nil
        return nil
      }
    }
    let sourceX = Int((box.minX - slide.frameMinX).rounded()) + Int(page.codeBlockOffsetPx(slide.block))
    return pagePlacement(
      id: id, rect: box, sourceX: sourceX, pageOffsetPx: offsetPx, viewTopPx: geometry.viewTopPx,
      viewHeightPx: geometry.viewHeightPx)
  }

  /// The sliding diagram's indicator thumb, as a page rect, and its opacity step; nil while it does not show.
  func diagramSlideThumb(at t: Double) -> (rect: CGRect, step: Int)? {
    guard let slide = diagramSlide, slide.imageID != nil, let page = slide.page, page === activePage,
      codeScroll.indicatorPage === page, codeScroll.indicatorBlock == slide.block,
      let rect = page.codeIndicatorThumbRect(slide.block)
    else { return nil }
    let step = codeScroll.fade.opacityStep(at: t)
    return step > 0 ? (rect, step) : nil
  }

  // MARK: Dragging

  /// The slop within which a press and release is a click: a link's, a diagram's.
  var clickSlopPx: Int { max(2, Int((3 * scale).rounded())) }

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
