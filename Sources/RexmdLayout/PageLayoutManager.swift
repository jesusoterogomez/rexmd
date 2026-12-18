import AppKit

extension NSAttributedString.Key {
  /// `BlockDecorations` over the characters of every decorated block.
  static let blockDecorations = NSAttributedString.Key("rexmd.blockDecorations")
  /// `InlineCodeChip`, over the characters of inline code.
  static let inlineCodeChip = NSAttributedString.Key("rexmd.inlineCodeChip")
}

/// Something drawn behind a block's text: a code box, a quote bar, an alert's bar and tint, a rule line,
/// the front-matter table border, or a list item's bullet or task box.
final class BlockDecoration: NSObject {
  enum Style {
    case codeBox(fill: CGColor, border: CGColor)
    case quoteBar(CGColor)
    case alert(bar: CGColor, tint: CGColor)
    case rule(CGColor)
    /// `keyColumnWidth` is measured from the block's left edge to the line between keys and values.
    case frontMatter(border: CGColor, keyColumnWidth: CGFloat)
    /// Drawn beside the first line of the decoration's range, with its left edge at `indent`.
    case listMarker(ListMarker)
    /// A drawn Mermaid diagram's paragraph: nothing is drawn. It is never put in the text; it only gives the diagram's
    /// box (`PageCodeBox`) its characters and left edge, so the diagram scrolls sideways as a code block does.
    case diagram
  }

  let style: Style
  /// The block's characters in the page's text storage.
  let range: NSRange
  /// The block's left edge, from the text container's left edge. The block runs to the container's right edge.
  let indent: CGFloat
  /// How far the block reaches above its first line of text.
  let topInset: CGFloat
  /// How far the block reaches below its last line's used rect, which includes that line's line spacing.
  let bottomInset: CGFloat

  init(style: Style, range: NSRange, indent: CGFloat, topInset: CGFloat, bottomInset: CGFloat) {
    self.style = style
    self.range = range
    self.indent = indent
    self.topInset = topInset
    self.bottomInset = bottomInset
  }
}

/// The decorations over a run of characters, outermost block first: the value of `.blockDecorations`.
///
/// Not a `[BlockDecoration]`: NSAttributedString keeps every distinct attribute dictionary of the process in one hash
/// table, and a bridged array hashes to its count, so the runs of every list item's marker collided there and building
/// a page took time quadratic in its decorated blocks. Equal, as an array would be, when it holds the same decorations
/// in the same order, and hashed from them. The hash is worked out once, since the table asks for it again each time it
/// grows.
final class BlockDecorations: NSObject {
  let decorations: [BlockDecoration]
  private let contentHash: Int

  init(_ decorations: [BlockDecoration]) {
    self.decorations = decorations
    var hasher = Hasher()
    for decoration in decorations { hasher.combine(ObjectIdentifier(decoration)) }
    contentHash = hasher.finalize()
  }

  override var hash: Int { contentHash }

  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? BlockDecorations else { return false }
    return other.decorations.count == decorations.count && zip(other.decorations, decorations).allSatisfy { $0 === $1 }
  }
}

/// The rounded box drawn behind inline code, and behind a `<kbd>` key with an outline. Measures are in device pixels.
final class InlineCodeChip: NSObject {
  let fill: CGColor
  /// The outline of a key; `nil` for inline code.
  let border: CGColor?
  /// The outline's thickness.
  let line: CGFloat
  let cornerRadius: CGFloat
  /// How far the chip reaches above the font's ascender and below its descender.
  let insetY: CGFloat
  /// How far the chip reaches left of the code's first glyph. The code's last character carries as much kerning, which
  /// the chip covers on the right.
  let paddingX: CGFloat

  init(fill: CGColor, border: CGColor? = nil, line: CGFloat = 1, cornerRadius: CGFloat, insetY: CGFloat, paddingX: CGFloat) {
    self.fill = fill
    self.border = border
    self.line = line
    self.cornerRadius = cornerRadius
    self.insetY = insetY
    self.paddingX = paddingX
  }
}

/// Strokes a `line`-thick outline just inside `box`, which is in whole pixels, following corners of `radius`.
func strokeRoundedOutline(of box: CGRect, radius: CGFloat, line: CGFloat, color: CGColor, in context: CGContext) {
  let outline = box.insetBy(dx: line / 2, dy: line / 2)
  let corner = max(0, min(radius - line / 2, outline.width / 2, outline.height / 2))
  context.saveGState()
  defer { context.restoreGState() }
  context.setStrokeColor(color)
  context.setLineWidth(line)
  context.addPath(CGPath(roundedRect: outline, cornerWidth: corner, cornerHeight: corner, transform: nil))
  context.strokePath()
}

/// A layout manager that draws block decorations and inline code chips under the text.
final class PageLayoutManager: NSLayoutManager {
  /// Measures used by the decorations, in device pixels.
  var codeCornerRadius: CGFloat = 0
  var frontMatterCornerRadius: CGFloat = 0
  var barWidth: CGFloat = 0
  var ruleThickness: CGFloat = 1
  var hairline: CGFloat = 1

  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
    if let context = NSGraphicsContext.current?.cgContext, let textStorage, let container = textContainers.first {
      let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
      for decoration in decorations(in: characters, of: textStorage) {
        draw(decoration, glyphsToShow: glyphsToShow, origin: origin, containerWidth: container.size.width, in: context)
      }
      // Inline code goes over the block decorations.
      drawInlineCodeChips(in: characters, of: textStorage, origin: origin, context: context)
    }
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
  }

  /// Every decoration touching `characters`, each once, outer blocks before the blocks inside them.
  private func decorations(in characters: NSRange, of textStorage: NSTextStorage) -> [BlockDecoration] {
    var seen = Set<ObjectIdentifier>()
    var found: [BlockDecoration] = []
    textStorage.enumerateAttribute(.blockDecorations, in: characters) { value, _, _ in
      for decoration in (value as? BlockDecorations)?.decorations ?? []
      where seen.insert(ObjectIdentifier(decoration)).inserted {
        found.append(decoration)
      }
    }
    return found
  }

  private func draw(
    _ decoration: BlockDecoration, glyphsToShow: NSRange, origin: NSPoint, containerWidth: CGFloat, in context: CGContext
  ) {
    let range = decoration.range
    guard range.length > 0 else { return }
    let firstGlyph = glyphIndexForCharacter(at: range.location)
    if case .listMarker(let marker) = decoration.style {
      let fragment = lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
      let center = fragment.minY + location(forGlyphAt: firstGlyph).y - marker.centerAboveBaseline
      // Whole pixels, so edges are crisp.
      let box = CGRect(
        x: (decoration.indent + origin.x).rounded(), y: (center + origin.y - marker.size / 2).rounded(),
        width: marker.size, height: marker.size)
      context.saveGState()
      defer { context.restoreGState() }
      marker.draw(in: box, context: context)
      return
    }
    let extent = verticalExtent(of: decoration)
    // The block's end may not be laid out yet; it is then below everything being drawn, so run past the clip.
    let top = extent.top
    let bottom =
      extent.bottom ?? context.boundingBoxOfClipPath.maxY - origin.y + 2 * max(codeCornerRadius, frontMatterCornerRadius)
    guard bottom > top else { return }
    // Whole pixels, so edges are crisp.
    let minY = (top + origin.y).rounded(), maxY = (bottom + origin.y).rounded()
    let minX = (decoration.indent + origin.x).rounded(), maxX = (containerWidth + origin.x).rounded()
    let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

    context.saveGState()
    defer { context.restoreGState() }
    switch decoration.style {
    case .codeBox(let fill, let border):
      let radius = min(codeCornerRadius, box.width / 2, box.height / 2)
      context.setFillColor(fill)
      context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.fillPath()
      strokeRoundedOutline(of: box, radius: radius, line: hairline, color: border, in: context)
    case .quoteBar(let color):
      context.setFillColor(color)
      context.fill(CGRect(x: box.minX, y: box.minY, width: barWidth, height: box.height))
    case .alert(let bar, let tint):
      // Rounded on the right like a code box; square on the left, where the bar is.
      let radius = min(codeCornerRadius, box.width / 2, box.height / 2)
      let tinted = CGMutablePath()
      tinted.move(to: CGPoint(x: box.minX, y: box.minY))
      tinted.addArc(
        tangent1End: CGPoint(x: box.maxX, y: box.minY), tangent2End: CGPoint(x: box.maxX, y: box.maxY), radius: radius)
      tinted.addArc(
        tangent1End: CGPoint(x: box.maxX, y: box.maxY), tangent2End: CGPoint(x: box.minX, y: box.maxY), radius: radius)
      tinted.addLine(to: CGPoint(x: box.minX, y: box.maxY))
      tinted.closeSubpath()
      context.setFillColor(tint)
      context.addPath(tinted)
      context.fillPath()
      context.setFillColor(bar)
      context.fill(CGRect(x: box.minX, y: box.minY, width: barWidth, height: box.height))
    case .rule(let color):
      let y = ((box.minY + box.maxY - ruleThickness) / 2).rounded()
      context.setFillColor(color)
      context.fill(CGRect(x: box.minX, y: y, width: box.width, height: ruleThickness))
    case .frontMatter(let border, let keyColumnWidth):
      drawFrontMatter(in: box, rows: range, keyColumnWidth: keyColumnWidth, color: border, origin: origin, context: context)
    case .listMarker, .diagram:
      break
    }
  }

  /// The top and bottom of a block decoration's box, from the text container's top; the bottom is nil while the block's
  /// last character is not laid out. Its first character must be laid out.
  func verticalExtent(of decoration: BlockDecoration) -> (top: CGFloat, bottom: CGFloat?) {
    let range = decoration.range
    let top = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: range.location), effectiveRange: nil).minY
      - decoration.topInset
    let lastCharacter = range.upperBound - 1
    guard lastCharacter < firstUnlaidCharacterIndex() else { return (top, nil) }
    let lastGlyph = glyphIndexForCharacter(at: lastCharacter)
    return (top, lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil).maxY + decoration.bottomInset)
  }

  /// A rounded chip behind each line's part of every run of inline code or keys in `characters`.
  ///
  /// A chip reaches `insetY` above the run's ascender and below its descender, around the baseline, so every chip of a
  /// font is as tall wherever it is, table cells included, and descenders stay clear of its edge. It is not cut to the
  /// line: chip text is smaller than the text around it, so its ascender and descender plus the inset stay within the
  /// line's own ascent and descent plus line spacing, and chips on adjacent lines stay apart. In a table cell, whose
  /// text has no line spacing, a chip on the cell's last line reaches a pixel or two into the cell's padding.
  private func drawInlineCodeChips(
    in characters: NSRange, of textStorage: NSTextStorage, origin: NSPoint, context: CGContext
  ) {
    textStorage.enumerateAttribute(.inlineCodeChip, in: characters) { value, run, _ in
      guard let chip = value as? InlineCodeChip,
        let font = textStorage.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont
      else { return }
      let glyphs = glyphRange(forCharacterRange: run, actualCharacterRange: nil)
      enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, lineGlyphs, _ in
        let part = NSIntersectionRange(lineGlyphs, glyphs)
        guard part.length > 0 else { return }
        let first = self.location(forGlyphAt: part.location)
        let left = fragment.minX + first.x - chip.paddingX
        // The next glyph on the line starts past the kerning of the code's last character, which is the chip's padding.
        let right =
          part.upperBound < lineGlyphs.upperBound
          ? fragment.minX + self.location(forGlyphAt: part.upperBound).x : used.maxX + chip.paddingX
        let baseline = fragment.minY + first.y
        let top = baseline - font.ascender - chip.insetY
        let bottom = baseline - font.descender + chip.insetY
        // Whole pixels, so edges are crisp; the height is rounded once, so every chip of a font is as tall.
        let minX = (left + origin.x).rounded(), maxX = (right + origin.x).rounded()
        let minY = (top + origin.y).rounded(), maxY = minY + (bottom - top).rounded()
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard box.width > 0, box.height > 0 else { return }
        let radius = min(chip.cornerRadius, box.height / 2)
        context.saveGState()
        context.setFillColor(chip.fill)
        context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        context.restoreGState()
        if let border = chip.border {
          strokeRoundedOutline(of: box, radius: radius, line: chip.line, color: border, in: context)
        }
      }
    }
  }

  /// The table border, a line between rows and a line between the key and value columns.
  private func drawFrontMatter(
    in box: CGRect, rows: NSRange, keyColumnWidth: CGFloat, color: CGColor, origin: NSPoint, context: CGContext
  ) {
    context.setFillColor(color)
    strokeRoundedOutline(of: box, radius: frontMatterCornerRadius, line: hairline, color: color, in: context)
    context.fill(CGRect(x: box.minX + keyColumnWidth, y: box.minY, width: hairline, height: box.height))
    // A line halfway between each row's text and the next row's text.
    guard let text = textStorage?.string as NSString? else { return }
    var previousBottom: CGFloat?
    text.enumerateSubstrings(in: rows, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, stop in
      guard paragraph.location < self.firstUnlaidCharacterIndex() else {
        stop.pointee = true
        return
      }
      let used = self.lineFragmentUsedRect(forGlyphAt: self.glyphIndexForCharacter(at: paragraph.location), effectiveRange: nil)
      if let previousBottom {
        let y = ((previousBottom + used.minY) / 2 + origin.y).rounded()
        context.fill(CGRect(x: box.minX, y: y, width: box.width, height: self.hairline))
      }
      let last = paragraph.length > 0 ? paragraph.upperBound - 1 : paragraph.location
      previousBottom = self.lineFragmentUsedRect(forGlyphAt: self.glyphIndexForCharacter(at: last), effectiveRange: nil).maxY
    }
  }
}
