import AppKit

/// Links: finding the one under a position, and drawing the hovered one underlined.
extension Page {
  /// The link whose text is at page position (`x`, `y`), or nil. Only laid-out text is looked at, so this never lays
  /// out, and a position beside a line's text or below it is no link.
  public func link(atX x: Double, y: Double) -> PageLink? {
    guard !links.isEmpty, laidCharacters > 0 else { return nil }
    let point = CGPoint(x: CGFloat(x) - typography.contentX, y: CGFloat(y) - textTop)
    guard point.y >= 0, point.y < laidHeight else { return nil }
    let glyph = layoutManager.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: nil)
    let character = layoutManager.characterIndexForGlyph(at: glyph)
    guard character < laidCharacters, let link = link(containingCharacter: character) else { return nil }
    let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
    return box.contains(point) ? link : nil
  }

  /// The link whose characters include `character`, or nil.
  func link(containingCharacter character: Int) -> PageLink? {
    // The last link starting at or before `character`: links are in page order and never nest.
    var low = 0, high = links.count
    while low < high {
      let middle = (low + high) / 2
      if links[middle].characters.location <= character { low = middle + 1 } else { high = middle }
    }
    guard low > 0, NSLocationInRange(character, links[low - 1].characters) else { return nil }
    return links[low - 1]
  }

  /// Page rects to redraw after `hoveredLink` changed from `old` to `new`: the laid-out lines of each.
  public func linkChangeRects(from old: NSRange?, to new: NSRange?) -> [CGRect] {
    var rects: [CGRect] = []
    for range in [old, new] {
      guard let range, let rect = laidOutRect(of: range), !rects.contains(rect) else { continue }
      rects.append(rect)
    }
    return rects
  }

  /// The underline of the hovered link among `glyphs`, in the accent colour: on each line, from the link's first
  /// character to its last, a hairline just under the baseline. A line holding only images gets none.
  func drawHoveredLink(in context: CGContext, glyphs: NSRange, origin: CGPoint) {
    guard let hovered = hoveredLink else { return }
    let range = NSIntersectionRange(hovered, NSRange(location: 0, length: laidCharacters))
    let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    let visible = NSIntersectionRange(shown, range)
    guard visible.length > 0 else { return }
    let text = storage.mutableString
    var lines: [CGRect] = []
    layoutManager.enumerateLineFragments(
      forGlyphRange: layoutManager.glyphRange(forCharacterRange: visible, actualCharacterRange: nil)
    ) { [self] rect, _, _, lineGlyphs, _ in
      let lineCharacters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
      var part = NSIntersectionRange(lineCharacters, visible)
      while part.length > 0, Self.isLineEnd(text.character(at: part.upperBound - 1)) { part.length -= 1 }
      guard part.length > 0, (part.location..<part.upperBound).contains(where: { text.character(at: $0) != 0xFFFC })
      else { return }
      let partGlyphs = layoutManager.glyphRange(forCharacterRange: part, actualCharacterRange: nil)
      let box = layoutManager.boundingRect(forGlyphRange: partGlyphs, in: container)
      let baseline = rect.minY + layoutManager.location(forGlyphAt: partGlyphs.location).y
      lines.append(
        CGRect(x: box.minX, y: (baseline + typography.px(2)).rounded(), width: box.width, height: typography.hairline))
    }
    guard !lines.isEmpty else { return }
    context.saveGState()
    context.setFillColor(theme.accent.cgColor)
    context.fill(lines.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    context.restoreGState()
  }

  private static func isLineEnd(_ character: unichar) -> Bool {
    character == 0x0A || character == 0x2028 || character == 0x20 || character == 0x09 || character == 0xA0
  }
}
