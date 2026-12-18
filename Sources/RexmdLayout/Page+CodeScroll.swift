import AppKit

/// Code blocks that scroll sideways.
///
/// A code line is not wrapped. TextKit lays out the glyphs of a line wider than the text column past the column's edge,
/// at their true positions, but its hit-testing and glyph bounds stop at that edge, so positions on code lines here are
/// worked out from glyph locations. Each code block (a box, numbered in page order) has a sideways offset; its code is
/// drawn shifted left by the offset and cut off at the box's padding, and the selection with it.
extension Page {
  // MARK: Scrolling

  /// The code block under page position (`x`, `y`) whose widest line is wider than its box, by its number in page
  /// order; nil over anything else. Only laid-out text is looked at, so this never lays out.
  public func scrollableCodeBlock(atX x: Double, y: Double) -> Int? {
    guard let index = codeBlock(atX: x, y: y), codeScrollRange(of: codeBoxes[index]) > 0 else { return nil }
    return index
  }

  /// Scrolls code block `index` sideways by `delta` device pixels, positive to show more of its right side, held to its
  /// range (clamped at both ends). Returns the page rects to redraw: the block's box, or none when what it shows did not
  /// change.
  public func scrollCodeBlock(_ index: Int, byPx delta: Double) -> [CGRect] {
    guard codeBoxes.indices.contains(index), delta.isFinite else { return [] }
    let old = codeOffsetExact(index)
    let new = Self.clampedCodeOffset(old + CGFloat(delta), range: codeScrollRange(of: codeBoxes[index]))
    codeOffsetPoints[index] = Double(new / typography.unit)
    guard new.rounded() != old.rounded() else { return [] }
    return codeBoxRect(index).map { [$0] } ?? []
  }

  /// Sets code block `index`'s sideways offset to `offset` device pixels, held to its range. Returns the page rects to
  /// redraw, as `scrollCodeBlock` does.
  public func setCodeBlockOffset(_ index: Int, toPx offset: Double) -> [CGRect] {
    guard codeBoxes.indices.contains(index), offset.isFinite else { return [] }
    return scrollCodeBlock(index, byPx: offset - Double(codeOffsetExact(index)))
  }

  /// How far code block `index` scrolls sideways, in device pixels; 0 for one that fits or does not exist.
  public func codeBlockRangePx(_ index: Int) -> Double {
    codeBoxes.indices.contains(index) ? Double(codeScrollRange(of: codeBoxes[index])) : 0
  }

  /// How far code block `index` is scrolled sideways, in device pixels, as drawn.
  public func codeBlockOffsetPx(_ index: Int) -> Double {
    codeBoxes.indices.contains(index) ? Double(codeOffsetPx(index)) : 0
  }

  /// Shows the sideways indicator of code block `index` at fade step `step` (3 solid, 2 and 1 fading), or none for nil
  /// or step 0. Returns the page rects to redraw.
  public func showCodeIndicator(_ index: Int?, step: Int) -> [CGRect] {
    let new = index.flatMap { codeBoxes.indices.contains($0) && step > 0 ? (box: $0, step: min(step, 3)) : nil }
    let old = codeIndicator
    guard old?.box != new?.box || old?.step != new?.step else { return [] }
    codeIndicator = new
    var rects: [CGRect] = []
    for box in [old?.box, new?.box].compactMap({ $0 }) {
      if let rect = codeIndicatorTrack(box)?.insetBy(dx: -1, dy: -1), !rects.contains(rect) { rects.append(rect) }
    }
    return rects
  }

  /// The page rect of code block `index`'s sideways indicator thumb at its current offset, as the page draws it when the
  /// indicator shows; nil while the box's end is not laid out.
  public func codeIndicatorThumbRect(_ index: Int) -> CGRect? {
    guard codeBoxes.indices.contains(index), let track = codeIndicatorTrack(index) else { return nil }
    return codeIndicatorThumb(index, in: track)
  }

  /// Every scrolled code block's sideways offset, by the block's code, for a page of the same file at another width,
  /// zoom or theme, or of its text after a reload (`restoreCodeScrollPositions`). Keyed by the code rather than the
  /// block's number, so a block added or removed above another leaves that one's offset where it was; offsets carried
  /// to this page for blocks not built yet are kept. In points of the layout, so the same columns show at another zoom.
  public var codeScrollPositions: [String: Double] {
    var positions = carriedCodeOffsets
    for (index, points) in codeOffsetPoints where codeBoxes.indices.contains(index) { positions[codeText(index)] = points }
    return positions
  }

  /// Takes the offsets `codeScrollPositions` gave on another page of the same file. Each goes to the first block with
  /// that code, now or when it is built; an offset past a block's range on this page is drawn at the end of the range.
  public func restoreCodeScrollPositions(_ positions: [String: Double]) {
    carriedCodeOffsets = positions
    applyCarriedCodeOffsets(from: 0)
  }

  /// Gives the built blocks from number `first` on the offsets carried for their code.
  func applyCarriedCodeOffsets(from first: Int) {
    guard !carriedCodeOffsets.isEmpty, first < codeBoxes.count else { return }
    for index in max(0, first)..<codeBoxes.count {
      if let points = carriedCodeOffsets.removeValue(forKey: codeText(index)) { codeOffsetPoints[index] = points }
    }
  }

  /// Block `index`'s code, as shown: its lines, each with its newline. For a diagram, its source after a mark no code
  /// starts with, so its offset is kept apart from a code block's with the same text.
  func codeText(_ index: Int) -> String {
    if let diagram = codeBoxes[index].diagram { return "\u{0}mermaid\u{0}" + diagram.key.source }
    return (storage.string as NSString).substring(with: codeBoxes[index].characters)
  }

  /// `offset` held to `0...range`.
  static func clampedCodeOffset(_ offset: CGFloat, range: CGFloat) -> CGFloat {
    min(max(offset, 0), max(range, 0))
  }

  // MARK: Geometry

  /// The number of the code box holding `character`, or nil.
  func codeBoxIndex(containing character: Int) -> Int? {
    let index = firstCodeBox(endingAfter: character)
    guard index < codeBoxes.count, codeBoxes[index].characters.location <= character else { return nil }
    return index
  }

  /// The numbers of the code boxes whose characters overlap `characters`.
  func codeBoxIndexes(overlapping characters: NSRange) -> Range<Int> {
    let first = firstCodeBox(endingAfter: characters.location)
    var end = first
    while end < codeBoxes.count, codeBoxes[end].characters.location < characters.upperBound { end += 1 }
    return first..<end
  }

  /// The first code box whose characters end after `character`; `codeBoxes.count` when none does.
  private func firstCodeBox(endingAfter character: Int) -> Int {
    var low = 0, high = codeBoxes.count
    while low < high {
      let middle = (low + high) / 2
      if codeBoxes[middle].characters.upperBound <= character { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// The x range, from the text container's left edge, in which a box's code shows: from its left padding to its right
  /// padding, in whole pixels of the page, so the code's edges fall between pixels and a picture of the code matches
  /// the tiles (`codeSlideStrip`). A diagram, which has no padding, shows across the column.
  func codeClip(of box: PageCodeBox) -> (minX: CGFloat, maxX: CGFloat) {
    guard box.diagram == nil else { return (box.decoration.indent, max(box.decoration.indent, container.size.width)) }
    let padding = typography.codePaddingX
    // `contentX` is a whole pixel, so a whole container x is a whole page x.
    let minX = (box.decoration.indent + padding).rounded()
    return (minX, max(minX, (container.size.width - padding).rounded()))
  }

  /// How far a box scrolls: its widest line's overhang past the right padding, in whole pixels; 0 when it fits.
  func codeScrollRange(of box: PageCodeBox) -> CGFloat {
    let clip = codeClip(of: box)
    return max(0, (clip.minX + box.textWidth - clip.maxX).rounded(.up))
  }

  /// Box `index`'s offset in device pixels, held to its range, before rounding.
  private func codeOffsetExact(_ index: Int) -> CGFloat {
    guard let points = codeOffsetPoints[index] else { return 0 }
    return Self.clampedCodeOffset(CGFloat(points) * typography.unit, range: codeScrollRange(of: codeBoxes[index]))
  }

  /// Box `index`'s offset in whole device pixels, as drawn.
  func codeOffsetPx(_ index: Int) -> CGFloat { codeOffsetExact(index).rounded() }

  /// Box `index`'s outline as a page rect, across its laid-out part; nil when none of it is laid out. A diagram's box is
  /// its picture, cut to the column.
  func codeBoxRect(_ index: Int) -> CGRect? {
    let box = codeBoxes[index]
    guard box.characters.location < laidCharacters else { return nil }
    if box.diagram != nil { return diagramBoxRect(box) }
    let extent = layoutManager.verticalExtent(of: box.decoration)
    let top = (textTop + extent.top).rounded(.down), bottom = (textTop + (extent.bottom ?? laidHeight)).rounded(.up)
    let minX = (typography.contentX + box.decoration.indent).rounded(.down)
    let maxX = (typography.contentX + container.size.width).rounded(.up)
    return CGRect(x: minX, y: top, width: maxX - minX, height: max(0, bottom - top))
  }

  /// A diagram's picture as a page rect, as it sits unscrolled, cut to the column; nil while it is not laid out.
  func diagramBoxRect(_ box: PageCodeBox) -> CGRect? {
    guard box.characters.location < laidCharacters, let picture = imageRect(at: box.characters.location) else {
      return nil
    }
    let minX = max(picture.minX, (typography.contentX + box.decoration.indent).rounded(.down))
    let maxX = min(picture.maxX, (typography.contentX + container.size.width).rounded(.up))
    return CGRect(x: minX, y: picture.minY, width: max(0, maxX - minX), height: picture.height)
  }

  /// The page rect of box `index`'s sideways indicator track: a thin band inside the box near its bottom edge, across the
  /// code's column. Nil while the box's end is not laid out.
  func codeIndicatorTrack(_ index: Int) -> CGRect? {
    let box = codeBoxes[index]
    guard box.characters.location < laidCharacters else { return nil }
    let bottom: CGFloat
    if box.diagram != nil {
      guard let picture = diagramBoxRect(box) else { return nil }
      bottom = picture.maxY
    } else {
      guard let end = layoutManager.verticalExtent(of: box.decoration).bottom else { return nil }
      bottom = (textTop + end).rounded()
    }
    let clip = codeClip(of: box)
    let thickness = max(1, typography.px(3).rounded()), inset = typography.px(3).rounded()
    let y = bottom - inset - thickness
    let minX = (typography.contentX + clip.minX).rounded(), maxX = (typography.contentX + clip.maxX).rounded()
    return CGRect(x: minX, y: y, width: max(0, maxX - minX), height: thickness)
  }

  /// Box `index`'s indicator thumb in `track`: as long as the share of the widest line that shows, at least 24 pt,
  /// and placed by the offset's share of the range.
  func codeIndicatorThumb(_ index: Int, in track: CGRect) -> CGRect {
    let box = codeBoxes[index]
    let range = codeScrollRange(of: box)
    let clip = codeClip(of: box)
    let visible = clip.maxX - clip.minX
    let length = min(track.width, max(typography.px(24), (track.width * visible / max(box.textWidth, 1)).rounded()))
    let fraction = range > 0 ? codeOffsetPx(index) / range : 0
    let x = (track.minX + (track.width - length) * fraction).rounded()
    return CGRect(x: x, y: track.minY, width: length, height: track.height)
  }

  // MARK: Code lines

  /// The line of a code box holding `character`: its line fragment, its glyphs, and the glyph of its newline.
  private func codeLine(holding character: Int) -> (fragment: CGRect, glyphs: NSRange, endGlyph: Int) {
    var glyphs = NSRange()
    let fragment = layoutManager.lineFragmentRect(
      forGlyphAt: layoutManager.glyphIndexForCharacter(at: character), effectiveRange: &glyphs,
      withoutAdditionalLayout: true)
    var endGlyph = glyphs.upperBound
    let text = storage.mutableString
    // Code lines end with a newline; it draws nothing, and its location is held to the column's edge.
    if endGlyph > glyphs.location,
      text.character(at: layoutManager.characterIndexForGlyph(at: endGlyph - 1)) == 0x0A
    {
      endGlyph -= 1
    }
    return (fragment, glyphs, endGlyph)
  }

  /// The left edge of `glyph` from the text container's left edge.
  private func glyphX(_ glyph: Int, fragment: CGRect) -> CGFloat {
    fragment.minX + layoutManager.location(forGlyphAt: glyph).x
  }

  /// The right edge of a code line's text, from the text container's left edge.
  private func codeLineEndX(fragment: CGRect, glyphs: NSRange, endGlyph: Int) -> CGFloat {
    var last = endGlyph - 1
    while last >= glyphs.location, layoutManager.propertyForGlyph(at: last) == .null { last -= 1 }
    guard last >= glyphs.location else { return glyphX(glyphs.location, fragment: fragment) }
    let character = layoutManager.characterIndexForGlyph(at: last)
    let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont
    let advance = font?.advancement(forCGGlyph: layoutManager.cgGlyph(at: last)).width ?? 0
    return glyphX(last, fragment: fragment) + advance
  }

  /// The x of boundary `index` on a code line, from the text container's left edge, unshifted.
  func codeX(atBoundary index: Int) -> CGFloat {
    let character = min(index, storage.length - 1)
    let line = codeLine(holding: character)
    let endCharacter = layoutManager.characterIndexForGlyph(at: line.endGlyph)
    if index >= endCharacter || line.endGlyph == line.glyphs.location {
      return codeLineEndX(fragment: line.fragment, glyphs: line.glyphs, endGlyph: line.endGlyph)
    }
    return glyphX(layoutManager.glyphIndexForCharacter(at: index), fragment: line.fragment)
  }

  /// The boundary nearest container x `x` on the code line holding `character`, in box `index` as shown: `x` left of the
  /// box's padding counts as at it, and the box's offset is added.
  func codeBoundary(atX x: CGFloat, onLineOf character: Int, box index: Int) -> Int {
    let target = max(x, codeClip(of: codeBoxes[index]).minX) + codeOffsetPx(index)
    let line = codeLine(holding: character)
    let start = line.glyphs.location, end = line.endGlyph
    let endCharacter = layoutManager.characterIndexForGlyph(at: end)
    guard end > start else { return endCharacter }
    // The last glyph whose left edge is at or before the target.
    var low = start, high = end
    while low < high {
      let middle = (low + high) / 2
      if glyphX(middle, fragment: line.fragment) <= target { low = middle + 1 } else { high = middle }
    }
    guard low > start else { return layoutManager.characterIndexForGlyph(at: start) }
    let glyph = low - 1
    let left = glyphX(glyph, fragment: line.fragment)
    let right =
      glyph + 1 < end
      ? glyphX(glyph + 1, fragment: line.fragment)
      : codeLineEndX(fragment: line.fragment, glyphs: line.glyphs, endGlyph: end)
    let after = target > (left + right) / 2 ? glyph + 1 : glyph
    return after >= end ? endCharacter : layoutManager.characterIndexForGlyph(at: after)
  }

  /// `rect`, a selection rect on a line of box `index` in unshifted container coordinates, shifted by the box's offset
  /// and cut to its visible column; nil when nothing of it shows.
  func shownCodeRect(_ rect: CGRect, box index: Int) -> CGRect? {
    let clip = codeClip(of: codeBoxes[index])
    let shifted = rect.offsetBy(dx: -codeOffsetPx(index), dy: 0)
    let minX = max(shifted.minX, clip.minX), maxX = min(shifted.maxX, clip.maxX)
    guard maxX > minX else { return nil }
    return CGRect(x: minX, y: shifted.minY, width: maxX - minX, height: shifted.height)
  }

  // MARK: Drawing

  /// Draws the glyphs of `glyphs`: code at its box's offset, cut off at the box's padding, the rest as laid out; then a
  /// shown sideways indicator. `rect` is the page rect being drawn.
  func drawText(_ glyphs: NSRange, origin: CGPoint, rect: CGRect, in context: CGContext) {
    var next = glyphs.location
    let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    for index in codeBoxIndexes(overlapping: characters) {
      let box = codeBoxes[index]
      let boxGlyphs = NSIntersectionRange(
        layoutManager.glyphRange(forCharacterRange: box.characters, actualCharacterRange: nil), glyphs)
      guard boxGlyphs.length > 0 else { continue }
      if boxGlyphs.location > next {
        layoutManager.drawGlyphs(forGlyphRange: NSRange(location: next, length: boxGlyphs.location - next), at: origin)
      }
      next = boxGlyphs.upperBound
      if index == hiddenCodeBox { continue }
      let clip = codeClip(of: box)
      context.saveGState()
      context.clip(to: CGRect(x: origin.x + clip.minX, y: rect.minY, width: clip.maxX - clip.minX, height: rect.height))
      context.translateBy(x: -codeOffsetPx(index), y: 0)
      layoutManager.drawGlyphs(forGlyphRange: boxGlyphs, at: origin)
      context.restoreGState()
    }
    if next < glyphs.upperBound {
      layoutManager.drawGlyphs(forGlyphRange: NSRange(location: next, length: glyphs.upperBound - next), at: origin)
    }
    drawCodeIndicator(in: rect, context: context)
  }

  /// The shown sideways indicator, where it meets `rect`: a rounded thumb in the foreground colour at 45 % when solid,
  /// as the page's scrollbar thumb is drawn.
  private func drawCodeIndicator(in rect: CGRect, context: CGContext) {
    guard let shown = codeIndicator, shown.box != hiddenCodeBox, let track = codeIndicatorTrack(shown.box),
      track.intersects(rect)
    else { return }
    let thumb = codeIndicatorThumb(shown.box, in: track)
    let alpha = 0.45 * CGFloat(shown.step) / 3
    let radius = thumb.height / 2
    context.saveGState()
    context.setFillColor(
      CGColor(
        srgbRed: CGFloat(theme.foreground.r) / 255, green: CGFloat(theme.foreground.g) / 255,
        blue: CGFloat(theme.foreground.b) / 255, alpha: alpha))
    context.addPath(CGPath(roundedRect: thumb, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.fillPath()
    context.restoreGState()
  }
}
