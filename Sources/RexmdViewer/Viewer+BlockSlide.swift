import AppKit
import RexmdLayout
import RexmdRender
import RexmdScroll
import RexmdTerminal

/// A wide block (a code block or a diagram wider than its column) sliding sideways, shown as a picture of its own over
/// the page's tiles.
///
/// Sideways scrolling changes a block's tiles, which are 512 px bands as wide as the page, and the terminal takes in
/// every tile handed to it again, at several milliseconds each: a step of a block on one tile is one tile, of a block
/// across a tile edge two, of a tall block several. So once a wide block starts moving, a picture of it at every offset
/// side by side is made once and placed over the part of the page where it moves; each step only places it again from
/// another x (a few hundred bytes, nothing taken in). Its indicator goes over it as a small image too. The tiles under
/// it are left as they were; once it rests (no drag, no stretch past an end, nothing animating it, and its indicator
/// has faded) they are drawn again at the new offset, and the picture goes in the same update as the new tiles. A
/// stretch past an end only places the picture further along, over the block's background it holds past each end.
///
/// A diagram's picture is its bitmap on the page's background, made off the main thread (`Page.diagramSlideSource`,
/// `ChromeRenderer.diagramSlide`), placed over its box. A code block's is drawn by the page itself, at once, over its
/// strip (`Page.codeSlideStrip`, `TileRasterizer.drawCodeSlide`): the column inside the box's padding, cut to the rows
/// near the view and, for very long lines, to the columns around what shows (`codeSlideRows`, `codeSlideColumns`). When
/// a step goes past the columns it holds, a new one is made around the new offset; when the view moves to rows it does
/// not hold, it ends and the tiles are drawn again.
struct BlockSlideState {
  weak var page: Page?
  let block: Int
  /// The page rect the picture shows in: a diagram's box; a code block's strip, cut to the rows the picture holds.
  let rect: CGRect
  /// The page x of the picture's left edge with the block unscrolled.
  let frameMinX: CGFloat
  /// The picture's width, so a step past its columns starts a new one.
  let pictureWidthPx: Int
  /// Which slide this is, so a picture finished for one already gone is thrown away.
  let job: Int
  /// The picture the terminal holds, once made.
  var imageID: UInt32?
  /// Whether the tiles under the picture show something older (another offset, another indicator step).
  var tilesBehind = false
  /// It rests: it goes once the tiles under it are drawn again.
  var isEnding = false

  /// The x of the picture shown at the left of `rect` with the block scrolled `offsetPx` and stretched `stretchPx` past
  /// an end (`SidewaysMotion.stretch`), in whole pixels.
  func sourceX(offsetPx: Double, stretchPx: Double = 0) -> Int {
    Int((rect.minX - frameMinX).rounded()) + Int(offsetPx) + Int(stretchPx.rounded())
  }
}

/// How far a wide block can stretch past either end, in points: the rubber band's dimension, which the stretch never
/// reaches (`SidewaysMotion.limitPx`).
let sidewaysBandPoints = 60.0

/// The sideways rubber band's dimension at `scale` pixels per point.
func sidewaysLimitPx(scale: Double) -> Double { sidewaysBandPoints * max(scale, 0) }

/// The columns a block's picture holds past each end of its code, for the stretch: more than the band can show.
func slideMarginPx(scale: Double) -> Int { Int(sidewaysLimitPx(scale: scale).rounded(.up)) + 1 }

/// `codeSlideColumns` with `marginPx` more columns before the code's first and after its last, numbered from the code's
/// first column (so the margin before it is negative).
func slidePictureColumns(
  offsetPx: Int, shownWidthPx: Int, totalWidthPx: Int, marginPx: Int, maxWidthPx: Int
) -> Range<Int>? {
  codeSlideColumns(
    offsetPx: offsetPx + marginPx, shownWidthPx: shownWidthPx, totalWidthPx: totalWidthPx + 2 * marginPx,
    maxWidthPx: maxWidthPx
  ).map { ($0.lowerBound - marginPx)..<($0.upperBound - marginPx) }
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

/// The columns of a wide code block's code at every offset side by side (`CodeSlideStrip.totalWidthPx`) that its
/// picture holds: all of them when they fit in `maxWidthPx`; otherwise `maxWidthPx` of them, centred on the
/// `shownWidthPx` that show at `offsetPx` and held inside the code. Nil when not even those fit.
func codeSlideColumns(offsetPx: Int, shownWidthPx: Int, totalWidthPx: Int, maxWidthPx: Int) -> Range<Int>? {
  guard shownWidthPx > 0, shownWidthPx <= maxWidthPx, totalWidthPx >= shownWidthPx else { return nil }
  guard totalWidthPx > maxWidthPx else { return 0..<totalWidthPx }
  let start = min(max(offsetPx - (maxWidthPx - shownWidthPx) / 2, 0), totalWidthPx - maxWidthPx)
  return start..<(start + maxWidthPx)
}

/// The page rows of a block's picture: those of the block's rows `box` within `marginPx` of the view, which shows page
/// rows from `viewTopPx` for `viewHeightPx`, so a small vertical move still finds them. Nil when the view shows none
/// of the block.
func codeSlideRows(box: Range<Int>, viewTopPx: Int, viewHeightPx: Int, marginPx: Int) -> Range<Int>? {
  guard box.lowerBound < viewTopPx + viewHeightPx, box.upperBound > viewTopPx else { return nil }
  return max(box.lowerBound, viewTopPx - marginPx)..<min(box.upperBound, viewTopPx + viewHeightPx + marginPx)
}

/// The widest a code block's picture is for `rows` rows: 8,192 px, and no more than 16 million pixels in all.
func maxCodeSlideWidthPx(rows: Int) -> Int {
  rows > 0 ? min(8_192, 16_000_000 / rows) : 8_192
}

/// Whether a slide whose picture, `pictureWidthPx` wide, shows in page rect `rect` from x `sourceX` still shows all the
/// block does: its columns hold what shows at the offset, and its rows the block's rows `box` that the view (page rows
/// from `viewTopPx` for `viewHeightPx`) shows.
func slideCovers(
  rect: CGRect, sourceX: Int, pictureWidthPx: Int, box: Range<Int>, viewTopPx: Int, viewHeightPx: Int
) -> Bool {
  guard sourceX >= 0, sourceX + Int(rect.width) <= pictureWidthPx else { return false }
  let shownTop = max(box.lowerBound, viewTopPx), shownBottom = min(box.upperBound, viewTopPx + viewHeightPx)
  return shownBottom <= shownTop || (shownTop >= Int(rect.minY) && shownBottom <= Int(rect.maxY))
}

extension Viewer {
  /// Rows kept above and below the view in a code block's picture, so a small vertical move keeps it.
  static let codeSlideMarginPx = 128

  // MARK: Sliding

  /// Block `block` of `page` (page `pageIndex`) moved sideways, changing `rects`: while its slide shows all of it, only
  /// the slide moves; otherwise a slide is started (a code block's at once; a diagram's is made off the main thread,
  /// and its tiles are drawn again meanwhile).
  func slideBlock(_ block: Int, on page: Page, changed rects: [CGRect], pageIndex: Int, at t: Double) {
    var tilesBehind = false
    if var slide = blockSlide, slide.page === page, slide.block == block {
      slide.isEnding = false
      if slide.imageID == nil {
        // A diagram's picture, still being made.
        blockSlide = slide
        redrawTiles(rects, pageIndex: pageIndex)
        return
      }
      if covers(slide, on: page) {
        if !rects.isEmpty { slide.tilesBehind = true }
        blockSlide = slide
        return
      }
      // Past the columns or rows its picture holds: a new one takes over, over the same tiles.
      tilesBehind = slide.tilesBehind
      blockSlide = nil
      if let id = slide.imageID { appendPending(Kitty.deleteImage(id: id)) }
    } else {
      dropBlockSlide()
      // Held at an end and not stretched past it: nothing moved, nothing to slide.
      if rects.isEmpty, sidewaysStretch(of: block, on: page) == 0 { return }
    }
    if page.isDiagram(block) {
      if tilesBehind, let box = page.codeBlockBox(block) {
        redrawTiles([box], pageIndex: pageIndex)
      }
      redrawTiles(rects, pageIndex: pageIndex)
      startDiagramSlide(block, on: page, at: t)
    } else if var slide = makeCodeSlide(block, on: page, at: t) {
      // The picture shows from this frame on, over tiles left as they were.
      slide.tilesBehind = tilesBehind || !rects.isEmpty
      blockSlide = slide
    } else {
      if tilesBehind, let box = page.codeBlockBox(block) {
        redrawTiles([box], pageIndex: pageIndex)
      }
      redrawTiles(rects, pageIndex: pageIndex)
    }
  }

  /// Whether `slide`, on `page`, still shows all its block shows, at the block's offset and stretch and the view's place.
  private func covers(_ slide: BlockSlideState, on page: Page) -> Bool {
    guard let geometry, let top = lastDrawnOffset, let box = page.codeBlockBox(slide.block) else { return true }
    return slideCovers(
      rect: slide.rect, sourceX: slideSourceX(slide, on: page), pictureWidthPx: slide.pictureWidthPx,
      box: Int(box.minY)..<Int(box.maxY), viewTopPx: top, viewHeightPx: geometry.viewHeightPx)
  }

  /// The x of `slide`'s picture shown at the left of its rect: from the block's offset, further along by its stretch.
  private func slideSourceX(_ slide: BlockSlideState, on page: Page) -> Int {
    slide.sourceX(
      offsetPx: page.codeBlockOffsetPx(slide.block), stretchPx: sidewaysStretch(of: slide.block, on: page))
  }

  /// Makes code block `block`'s picture, drawn now and queued for the terminal: its strip near the view, all its
  /// columns or those around its offset, with the block's background past each end for a stretch
  /// (`slidePictureColumns`). Nil when it cannot be made (the view shows none of it, the lines are too long for even one
  /// view of them, or no shared memory), and the block's tiles are drawn again instead.
  private func makeCodeSlide(_ block: Int, on page: Page, at t: Double) -> BlockSlideState? {
    guard let geometry, let top = lastDrawnOffset, mayMakeChrome(.blockSlide, at: t),
      let strip = page.codeSlideStrip(block),
      let rows = codeSlideRows(
        box: Int(strip.rect.minY)..<Int(strip.rect.maxY), viewTopPx: top, viewHeightPx: geometry.viewHeightPx,
        marginPx: Self.codeSlideMarginPx),
      let columns = slidePictureColumns(
        offsetPx: Int(page.codeBlockOffsetPx(block)), shownWidthPx: Int(strip.rect.width),
        totalWidthPx: strip.totalWidthPx, marginPx: slideMarginPx(scale: scale),
        maxWidthPx: maxCodeSlideWidthPx(rows: rows.count))
    else { return nil }
    guard
      let name = terminal.share(widthPx: columns.count, heightPx: rows.count, at: t, fill: {
        TileRasterizer.drawCodeSlide(page: page, block: block, columns: columns, rows: rows, into: $0)
      })
    else {
      chromeLost(.blockSlide, at: t, reason: "cannot be made")
      return nil
    }
    let id = newImageID()
    appendPending(Kitty.transmitShared(id: id, width: columns.count, height: rows.count, shmName: name))
    blockSlideJobs += 1
    let rect = CGRect(
      x: strip.rect.minX, y: CGFloat(rows.lowerBound), width: strip.rect.width, height: CGFloat(rows.count))
    return BlockSlideState(
      page: page, block: block, rect: rect,
      frameMinX: strip.rect.minX + CGFloat(columns.lowerBound), pictureWidthPx: columns.count, job: blockSlideJobs,
      imageID: id)
  }

  /// Starts diagram `block`'s slide: its picture is made off the main thread, straight into shared memory, with the
  /// page behind it past each end for a stretch.
  private func startDiagramSlide(_ block: Int, on page: Page, at t: Double) {
    guard mayMakeChrome(.blockSlide, at: t), let source = page.diagramSlideSource(block),
      let box = page.codeBlockBox(block)
    else { return }
    blockSlideJobs += 1
    let job = blockSlideJobs
    let margin = slideMarginPx(scale: scale), width = source.widthPx + 2 * margin
    blockSlide = BlockSlideState(
      page: page, block: block, rect: box, frameMinX: source.frame.minX - CGFloat(margin), pictureWidthPx: width,
      job: job)
    let terminal = terminal
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let name = terminal.share(widthPx: width, heightPx: source.heightPx, at: monotonicSeconds()) {
        ChromeRenderer.diagramSlide(source, marginPx: margin, into: $0)
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.blockSlide?.job == job else {
            if let name { unlinkSharedTile(name) }
            return
          }
          guard let name else {
            self.blockSlide = nil
            self.chromeLost(.blockSlide, at: monotonicSeconds(), reason: "cannot be made")
            return
          }
          let id = self.newImageID()
          self.appendPending(
            Kitty.transmitShared(id: id, width: width, height: source.heightPx, shmName: name))
          self.blockSlide?.imageID = id
        }
      }
    }
  }

  /// Code block `block` of `page` (page `pageIndex`) changed `rects` (its indicator): drawn again, unless the block is
  /// sliding, whose picture covers them until it rests.
  func invalidateCode(_ rects: [CGRect], block: Int, on page: Page, pageIndex: Int) {
    if let slide = blockSlide, slide.page === page, slide.block == block {
      if slide.imageID == nil {
        redrawTiles(rects, pageIndex: pageIndex)
      } else if !rects.isEmpty {
        blockSlide?.tilesBehind = true
      }
      return
    }
    invalidate(rects, pageIndex: pageIndex)
  }

  /// Page `pageIndex` changed `rects` other than by sliding (a selection, a find match, colours arriving): a slide over
  /// any of them shows what is no longer there, so it ends, and the tiles under it are drawn again.
  func endBlockSlide(touching rects: [CGRect], pageIndex: Int) {
    guard let slide = blockSlide, let page = slide.page, pages.indices.contains(pageIndex), pages[pageIndex] === page,
      rects.contains(where: { $0.intersects(slide.rect) })
    else { return }
    dropBlockSlide()
  }

  /// Ends the slide at once: its picture goes, and the tiles under it are drawn again.
  func dropBlockSlide() {
    guard let slide = blockSlide else { return }
    blockSlide = nil
    if let id = slide.imageID { appendPending(Kitty.deleteImage(id: id)) }
    if slide.tilesBehind, let page = slide.page, let index = pages.firstIndex(where: { $0 === page }),
      let box = page.codeBlockBox(slide.block)
    {
      redrawTiles([box], pageIndex: index)
    }
  }

  /// The terminal lost image `id`: when it was the slide's, the slide ends. Returns whether it was.
  func blockSlideLost(_ id: UInt32) -> Bool {
    guard let slide = blockSlide, slide.imageID == id else { return false }
    blockSlide?.imageID = nil
    dropBlockSlide()
    return true
  }

  /// Once a frame, before drawing: starts ending a slide that rests, or ends it at once when its page is no longer
  /// shown in preview, or when the view moved to rows of its block its picture does not hold.
  func stepBlockSlide(at t: Double) {
    guard var slide = blockSlide else { return }
    guard let page = slide.page, page === activePage, mode == .preview, diagramViewer == nil, isShowingPage,
      page.isWideDiagram(slide.block) || page.codeSlideStrip(slide.block) != nil,
      slide.imageID == nil || covers(slide, on: page)
    else {
      dropBlockSlide()
      return
    }
    let indicatorShows =
      codeScroll.indicatorPage === page && codeScroll.indicatorBlock == slide.block
      && codeScroll.fade.opacityStep(at: t) > 0
    if isBlockMoving(slide.block, on: page) || indicatorShows {
      slide.isEnding = false
    } else if slide.imageID == nil {
      // Still being made and no longer needed: the tiles show it as it is.
      blockSlide = nil
      return
    } else if !slide.isEnding {
      slide.isEnding = true
      if slide.tilesBehind, let index = pages.firstIndex(where: { $0 === page }), let box = page.codeBlockBox(slide.block) {
        slide.tilesBehind = false
        redrawTiles([box], pageIndex: index)
      }
    }
    blockSlide = slide
  }

  /// This frame's placement of the slide, on page `pageIndex` drawn from `offsetPx`; nil when none shows. A slide that
  /// is ending goes once none of the `visible` tiles under it still needs drawing, deleted in this frame's update, which
  /// also holds those tiles.
  func blockSlideFrameImage(
    pageIndex: Int, offsetPx: Int, visible: Set<TileKey>, needsTile: (TileKey) -> Bool
  ) -> FrameImage? {
    guard let geometry, let slide = blockSlide, let id = slide.imageID, let page = slide.page, page === activePage
    else { return nil }
    if slide.isEnding {
      let under = TileRasterizer.tileIndexes(intersecting: slide.rect).map { TileKey(page: pageIndex, index: $0) }
      if !under.contains(where: { visible.contains($0) && needsTile($0) }) {
        appendPending(Kitty.deleteImage(id: id))
        blockSlide = nil
        return nil
      }
    }
    return pagePlacement(
      id: id, rect: slide.rect, sourceX: slideSourceX(slide, on: page), pageOffsetPx: offsetPx, viewTopPx: geometry.viewTopPx, viewHeightPx: geometry.viewHeightPx)
  }

  /// The sliding block's indicator thumb, as a page rect, and its opacity step; nil while it does not show.
  func blockSlideThumb(at t: Double) -> (rect: CGRect, step: Int)? {
    guard let slide = blockSlide, slide.imageID != nil, let page = slide.page, page === activePage,
      codeScroll.indicatorPage === page, codeScroll.indicatorBlock == slide.block,
      let rect = page.codeIndicatorThumbRect(slide.block)
    else { return nil }
    let step = codeScroll.fade.opacityStep(at: t)
    return step > 0 ? (rect, step) : nil
  }
}
