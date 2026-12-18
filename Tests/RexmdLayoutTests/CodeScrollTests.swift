import AppKit
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// Code blocks that scroll sideways: their range, offsets, hit-testing, selection, copying and drawing.
@MainActor @Suite struct CodeScrollTests {
  static let longLine = String(repeating: "abcdefghij", count: 30)
  static let markdown = "Intro text\n\n```\n\(longLine)\nshort\n\n```\n\nBetween\n\n```\nfits\n```\n\nEnd"

  func preview(_ markdown: String = Self.markdown, zoom: Double = 1) -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: zoom), images: NoImages(), highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    return page
  }

  func range(of text: String, in page: Page) -> NSRange {
    page.storage.mutableString.range(of: text)
  }

  /// The page position of the middle of the line holding character `index`, at page x `x`.
  func point(onLineOf index: Int, x: CGFloat, in page: Page) -> (x: Double, y: Double) {
    let line = page.lineFragment(ofCharacter: index)
    return (Double(x), Double(page.textTop + line.midY))
  }

  /// The page x of the left edge of character `index`'s glyph, unshifted.
  func glyphX(_ index: Int, in page: Page) -> CGFloat {
    page.typography.contentX + page.codeX(atBoundary: index)
  }

  @Test func onlyABlockWiderThanItsBoxScrolls() throws {
    let page = preview()
    #expect(page.codeBoxes.count == 2)
    let wide = page.codeBoxes[0]
    let clip = page.codeClip(of: wide)
    // The range is the widest line's overhang past the right padding, in whole pixels.
    #expect(page.codeScrollRange(of: wide) == (clip.minX + wide.textWidth - clip.maxX).rounded(.up))
    #expect(page.codeScrollRange(of: page.codeBoxes[1]) == 0)
    let long = range(of: Self.longLine, in: page)
    let inWide = point(onLineOf: long.location, x: page.typography.contentX + clip.minX + 40, in: page)
    #expect(page.scrollableCodeBlock(atX: inWide.x, y: inWide.y) == 0)
    let fits = range(of: "fits", in: page)
    let inFits = point(onLineOf: fits.location, x: page.typography.contentX + clip.minX + 4, in: page)
    #expect(page.scrollableCodeBlock(atX: inFits.x, y: inFits.y) == nil)
    let intro = point(onLineOf: range(of: "Intro", in: page).location, x: page.typography.contentX + 10, in: page)
    #expect(page.scrollableCodeBlock(atX: intro.x, y: intro.y) == nil)
  }

  @Test func onlyABlockThatScrollsSidewaysIsASwipeTarget() throws {
    let page = preview()
    let wide = try #require(page.codeBlockBox(0))
    #expect(page.swipeTargetRects(fromY: 0, toY: Double(page.heightPx)) == [wide])
    // Only blocks across the asked band are looked at.
    #expect(page.swipeTargetRects(fromY: Double(wide.minY) - 20, toY: Double(wide.minY) + 1) == [wide])
    #expect(page.swipeTargetRects(fromY: Double(wide.maxY) + 1, toY: Double(page.heightPx)).isEmpty)
    #expect(page.swipeTargetRects(fromY: 0, toY: Double(wide.minY) - 1).isEmpty)
    // The raw page's lines wrap: nothing there scrolls sideways.
    let raw = Page(
      raw: parseMarkdown(Data(Self.markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1))
    raw.ensureLayout(throughY: .infinity)
    #expect(raw.swipeTargetRects(fromY: 0, toY: Double(raw.heightPx)).isEmpty)
  }

  @Test func swipeTargetsAreFoundAmongManyBlocks() throws {
    let blocks = (0..<40).map { $0 % 3 == 0 ? "```\n\(Self.longLine)\n```" : "```\nfits \($0)\n```" }
    let page = preview("Intro\n\n" + blocks.joined(separator: "\n\nText between.\n\n") + "\n\nEnd")
    let wide = (0..<40).filter { $0 % 3 == 0 }.compactMap { page.codeBlockBox($0) }
    #expect(wide.count == 14)
    #expect(page.swipeTargetRects(fromY: 0, toY: Double(page.heightPx)) == wide)
    let middle = wide[7]
    #expect(page.swipeTargetRects(fromY: Double(middle.minY), toY: Double(middle.maxY)) == [middle])
  }

  @Test func theMeasuredWidthMatchesTheLaidOutLine() {
    let page = preview()
    let long = range(of: Self.longLine, in: page)
    let laidOutEnd = page.codeX(atBoundary: long.upperBound)
    let clip = page.codeClip(of: page.codeBoxes[0])
    #expect(abs(laidOutEnd - (clip.minX + page.codeBoxes[0].textWidth)) < 1)
  }

  @Test func offsetsAreHeldToTheRange() {
    let page = preview()
    let range = page.codeScrollRange(of: page.codeBoxes[0])
    #expect(page.scrollCodeBlock(0, byPx: -50).isEmpty)
    #expect(page.codeBlockOffsetPx(0) == 0)
    #expect(!page.scrollCodeBlock(0, byPx: 120).isEmpty)
    #expect(page.codeBlockOffsetPx(0) == 120)
    _ = page.scrollCodeBlock(0, byPx: 1_000_000)
    #expect(page.codeBlockOffsetPx(0) == Double(range))
    #expect(page.scrollCodeBlock(0, byPx: 10).isEmpty)
    // Small steps add up instead of rounding away.
    _ = page.scrollCodeBlock(0, byPx: -Double(range))
    for _ in 0..<4 { _ = page.scrollCodeBlock(0, byPx: 0.4) }
    #expect(page.codeBlockOffsetPx(0) == 2)
    // A block that fits never moves.
    #expect(page.scrollCodeBlock(1, byPx: 30).isEmpty)
    #expect(page.codeBlockOffsetPx(1) == 0)
    #expect(Page.clampedCodeOffset(-3, range: 10) == 0)
    #expect(Page.clampedCodeOffset(13, range: 10) == 10)
    #expect(Page.clampedCodeOffset(4, range: -1) == 0)
  }

  @Test func anOffsetCanBeSetOutrightHeldToTheRange() throws {
    let page = preview()
    let range = page.codeBlockRangePx(0)
    #expect(range == Double(page.codeScrollRange(of: page.codeBoxes[0])) && range > 100)
    #expect(page.codeBlockRangePx(1) == 0)
    #expect(page.codeBlockRangePx(7) == 0)
    let box = try #require(page.codeBoxRect(0))
    #expect(page.setCodeBlockOffset(0, toPx: 40.4) == [box])
    #expect(page.codeBlockOffsetPx(0) == 40)
    // Drawn at the same whole pixel: nothing to redraw, but the fraction is kept.
    #expect(page.setCodeBlockOffset(0, toPx: 40.3).isEmpty)
    #expect(page.scrollCodeBlock(0, byPx: 0.3).count == 1)
    #expect(page.codeBlockOffsetPx(0) == 41)
    _ = page.setCodeBlockOffset(0, toPx: range + 500)
    #expect(page.codeBlockOffsetPx(0) == range)
    _ = page.setCodeBlockOffset(0, toPx: -5)
    #expect(page.codeBlockOffsetPx(0) == 0)
    #expect(page.setCodeBlockOffset(0, toPx: .nan).isEmpty)
    #expect(page.setCodeBlockOffset(9, toPx: 10).isEmpty)
  }

  @Test func aScrollRedrawsOnlyTheBlocksBox() throws {
    let page = preview()
    let rects = page.scrollCodeBlock(0, byPx: 80)
    #expect(rects.count == 1)
    let box = try #require(page.codeBoxRect(0))
    #expect(rects[0] == box)
    // The box, not the paragraphs around it.
    let intro = page.laidOutRect(of: range(of: "Intro", in: page))!
    let between = page.laidOutRect(of: range(of: "Between", in: page))!
    #expect(box.minY >= intro.maxY - 1 && box.maxY <= between.minY + 1)
  }

  @Test func hitTestingAddsTheBlocksOffset() {
    let page = preview()
    let long = range(of: Self.longLine, in: page)
    let target = long.location + 10
    let x = glyphX(target, in: page) + 2
    let at = point(onLineOf: long.location, x: x, in: page)
    #expect(page.characterIndex(atX: at.x, y: at.y) == target)
    // Scrolled by 5 glyphs' width: the same place now shows 5 characters further on.
    let advance = glyphX(long.location + 1, in: page) - glyphX(long.location, in: page)
    _ = page.scrollCodeBlock(0, byPx: Double(advance * 5))
    #expect(page.characterIndex(atX: at.x, y: at.y) == target + 5)
    // Past the clipped part, on characters TextKit's own hit-testing does not reach.
    let farTarget = long.location + 200
    _ = page.scrollCodeBlock(0, byPx: Double(glyphX(farTarget, in: page) - glyphX(long.location + 15, in: page)))
    let shownX = glyphX(farTarget, in: page) - CGFloat(page.codeBlockOffsetPx(0)) + 2
    #expect(page.characterIndex(atX: Double(shownX), y: at.y) == farTarget)
    // Left of the box's padding counts as at it: the first character shown.
    let firstShown = page.characterIndex(atX: Double(page.typography.contentX + page.codeClip(of: page.codeBoxes[0]).minX), y: at.y)
    #expect(page.characterIndex(atX: Double(page.typography.contentX), y: at.y) == firstShown)
    // Far right: the line's end.
    #expect(page.characterIndex(atX: 5000, y: at.y) == long.upperBound)
  }

  @Test func theSelectionMovesWithTheBlockAndStaysInTheBox() {
    let page = preview()
    let long = range(of: Self.longLine, in: page)
    let clip = page.codeClip(of: page.codeBoxes[0])
    page.selection = NSRange(location: long.location + 2, length: 4)
    let glyphs = page.layoutManager.glyphRange(forCharacterRange: long, actualCharacterRange: nil)
    let before = page.selectionRects(in: glyphs)
    #expect(before.count == 1)
    #expect(abs(before[0].minX - page.codeX(atBoundary: long.location + 2)) < 0.5)
    _ = page.scrollCodeBlock(0, byPx: 20)
    let after = page.selectionRects(in: glyphs)
    #expect(after.count == 1)
    #expect(abs(after[0].minX - (before[0].minX - 20)) < 0.5)
    // Scrolled past the selection: cut at the left padding, or gone.
    _ = page.scrollCodeBlock(0, byPx: 200)
    #expect(page.selectionRects(in: glyphs).allSatisfy { $0.minX >= clip.minX - 0.5 })
    // A selection through the line's end reaches no further than the right padding.
    page.selection = NSRange(location: long.location, length: long.length + 1)
    let whole = page.selectionRects(in: glyphs)
    #expect(!whole.isEmpty)
    #expect(whole.allSatisfy { $0.minX >= clip.minX - 0.5 && $0.maxX <= clip.maxX + 0.5 })
  }

  @Test func copyingGivesTheWholeLine() {
    let page = preview()
    _ = page.scrollCodeBlock(0, byPx: 300)
    let long = range(of: Self.longLine, in: page)
    let at = point(onLineOf: long.location, x: page.typography.contentX + 200, in: page)
    let index = page.characterIndex(atX: at.x, y: at.y)
    page.selection = page.range(of: .paragraph, at: index)
    #expect(page.plainText(for: page.selection!) == Self.longLine)
  }

  @Test func offsetsCarryToAPageAtAnotherZoom() {
    let page = preview()
    _ = page.scrollCodeBlock(0, byPx: 100)
    let zoomed = preview(zoom: 2)
    zoomed.restoreCodeScrollPositions(page.codeScrollPositions)
    // The same columns: twice the pixels at twice the zoom.
    #expect(zoomed.codeBlockOffsetPx(0) == 200)
    // Past the range on a page where the block is narrower: drawn at the range's end.
    let wide = Page(
      preview: parseMarkdown(Data(Self.markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 4000, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
    wide.ensureLayout(throughY: .infinity)
    _ = page.scrollCodeBlock(0, byPx: 1_000_000)
    wide.restoreCodeScrollPositions(page.codeScrollPositions)
    #expect(wide.codeBlockOffsetPx(0) == Double(wide.codeScrollRange(of: wide.codeBoxes[0])))
  }

  /// Offsets go with the block's code: a reload that adds a wide block above leaves the offset on the block that had it,
  /// and a page laid out only partly keeps the offsets of blocks it has not built yet.
  @Test func offsetsFollowTheirBlockThroughAReloadThatAddsOneAbove() {
    let page = preview()
    _ = page.scrollCodeBlock(0, byPx: 100)
    let other = String(repeating: "zyxwvutsrq", count: 30)
    let reloaded = preview("```\n\(other)\n```\n\n" + Self.markdown)
    reloaded.restoreCodeScrollPositions(page.codeScrollPositions)
    #expect(reloaded.codeBlockOffsetPx(0) == 0)
    #expect(reloaded.codeBlockOffsetPx(1) == 100)
    // Carried through a page that never built the block, to the next one.
    let unbuilt = Page(
      preview: parseMarkdown(Data(Self.markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
    unbuilt.restoreCodeScrollPositions(page.codeScrollPositions)
    let next = preview()
    next.restoreCodeScrollPositions(unbuilt.codeScrollPositions)
    #expect(next.codeBlockOffsetPx(0) == 100)
  }

  @Test func theIndicatorShowsInsideTheBoxNearItsBottom() throws {
    let page = preview()
    let box = try #require(page.codeBoxRect(0))
    let track = try #require(page.codeIndicatorTrack(0))
    #expect(box.contains(track))
    #expect(box.maxY - track.maxY <= page.typography.px(4))
    let rects = page.showCodeIndicator(0, step: 3)
    #expect(rects.count == 1 && rects[0].contains(track))
    #expect(page.showCodeIndicator(0, step: 3).isEmpty)
    #expect(page.showCodeIndicator(0, step: 0).count == 1)
    #expect(page.codeIndicator == nil)
    // The thumb runs from the left end at offset 0 to the right end at the range's end.
    #expect(page.codeIndicatorThumb(0, in: track).minX == track.minX)
    _ = page.scrollCodeBlock(0, byPx: 1_000_000)
    #expect(abs(page.codeIndicatorThumb(0, in: track).maxX - track.maxX) <= 1)
  }

  @Test func longLinesAreCutAtTheBoxsPadding() throws {
    let page = preview()
    let box = try #require(page.codeBoxRect(0))
    let clip = page.codeClip(of: page.codeBoxes[0])
    let long = range(of: Self.longLine, in: page)
    // The line's text, below the box's rounded top edge.
    let line = page.layoutManager.lineFragmentUsedRect(
      forGlyphAt: page.layoutManager.glyphIndexForCharacter(at: long.location), effectiveRange: nil)
    let top = Int((page.textTop + line.minY).rounded(.up)), height = Int(line.height) - 1
    #expect(CGFloat(top) > box.minY + page.typography.codeCornerRadius)
    let fill = Theme.fallbackDark.codeBackground
    for offset in [0.0, 333] {
      _ = page.scrollCodeBlock(0, byPx: offset - page.codeBlockOffsetPx(0))
      let ctx = bitmap(width: 1200, height: height)
      page.draw(rect: CGRect(x: 0, y: top, width: 1200, height: height), in: ctx)
      // Text shows inside the column.
      let column = Int(page.typography.contentX + clip.minX)..<Int(page.typography.contentX + clip.maxX)
      #expect(column.contains { x in (0..<height).contains { pixel(ctx, x: x, y: $0) != fill } })
      // Nothing but the box's fill in its right padding, inside the outline, nor past the box.
      let rightPadding = Int((page.typography.contentX + clip.maxX).rounded(.up))..<Int(box.maxX) - 2
      for x in rightPadding { for y in 0..<height { #expect(pixel(ctx, x: x, y: y) == fill) } }
      for x in Int(box.maxX)..<1200 { for y in 0..<height { #expect(pixel(ctx, x: x, y: y) == Theme.fallbackDark.background) } }
      // Nor in its left padding, where scrolled text would otherwise show.
      let leftPadding = Int(box.minX) + 2..<Int((page.typography.contentX + clip.minX).rounded(.down))
      for x in leftPadding { for y in 0..<height { #expect(pixel(ctx, x: x, y: y) == fill) } }
    }
  }
}
