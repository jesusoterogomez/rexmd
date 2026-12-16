import AppKit

extension NSAttributedString.Key {
  /// `[BlockDecoration]`, outermost block first, over the characters of every decorated block.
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

/// A list item's bullet or task box. Measures are in device pixels.
struct ListMarker {
  enum Shape {
    case disc, ring, square
    case taskBox(checked: Bool)
  }

  var shape: Shape
  /// The width and height of the shape.
  var size: CGFloat
  /// How far the shape's centre sits above the baseline of the line it marks.
  var centerAboveBaseline: CGFloat
  /// The fill of a bullet or a checked box, or the outline of an open box.
  var color: CGColor
  /// The thickness of a ring or of an open box's outline.
  var line: CGFloat
  /// A task box's corner radius.
  var cornerRadius: CGFloat = 0
  /// The tick in a checked box.
  var tick: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
}

/// The rounded box drawn behind inline code. Measures are in device pixels.
final class InlineCodeChip: NSObject {
  let fill: CGColor
  let cornerRadius: CGFloat
  /// Inset from the top and bottom of the line, its line spacing left out.
  let insetY: CGFloat
  /// How far the chip reaches left of the code's first glyph. The code's last character carries as much kerning, which
  /// the chip covers on the right.
  let paddingX: CGFloat

  init(fill: CGColor, cornerRadius: CGFloat, insetY: CGFloat, paddingX: CGFloat) {
    self.fill = fill
    self.cornerRadius = cornerRadius
    self.insetY = insetY
    self.paddingX = paddingX
  }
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
      for decoration in value as? [BlockDecoration] ?? [] where seen.insert(ObjectIdentifier(decoration)).inserted {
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
      draw(marker, in: box, context: context)
      return
    }
    let top = lineFragmentUsedRect(forGlyphAt: firstGlyph, effectiveRange: nil).minY - decoration.topInset
    // The block's end may not be laid out yet; it is then below everything being drawn, so run past the clip.
    let lastCharacter = range.upperBound - 1
    let bottom: CGFloat
    if lastCharacter < firstUnlaidCharacterIndex() {
      let lastGlyph = glyphIndexForCharacter(at: lastCharacter)
      bottom = lineFragmentUsedRect(forGlyphAt: lastGlyph, effectiveRange: nil).maxY + decoration.bottomInset
    } else {
      bottom = context.boundingBoxOfClipPath.maxY - origin.y + 2 * max(codeCornerRadius, frontMatterCornerRadius)
    }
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
      strokeOutline(of: box, radius: radius, color: border, context: context)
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
    case .listMarker:
      break
    }
  }

  /// A `hairline` outline just inside `box`, with corners of `radius`.
  private func strokeOutline(of box: CGRect, radius: CGFloat, color: CGColor, context: CGContext) {
    let outline = box.insetBy(dx: hairline / 2, dy: hairline / 2)
    let inner = max(0, min(radius - hairline / 2, outline.width / 2, outline.height / 2))
    context.setStrokeColor(color)
    context.setLineWidth(hairline)
    context.addPath(CGPath(roundedRect: outline, cornerWidth: inner, cornerHeight: inner, transform: nil))
    context.strokePath()
  }

  /// A bullet or task box filling `box`, which is in whole pixels.
  private func draw(_ marker: ListMarker, in box: CGRect, context: CGContext) {
    context.setFillColor(marker.color)
    switch marker.shape {
    case .disc:
      context.fillEllipse(in: box)
    case .ring:
      // The inner circle cut out of the outer one, so the outer edge stays where it is.
      context.addEllipse(in: box)
      context.addEllipse(in: box.insetBy(dx: marker.line, dy: marker.line))
      context.fillPath(using: .evenOdd)
    case .square:
      let side = (marker.size * 0.9).rounded()
      let inset = ((marker.size - side) / 2).rounded(.down)
      context.fill(CGRect(x: box.minX + inset, y: box.minY + inset, width: side, height: side))
    case .taskBox(let checked):
      let radius = marker.cornerRadius
      context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
      if checked {
        context.fillPath()
        let tick = CGMutablePath()
        tick.move(to: CGPoint(x: box.minX + 0.27 * box.width, y: box.minY + 0.53 * box.height))
        tick.addLine(to: CGPoint(x: box.minX + 0.44 * box.width, y: box.minY + 0.70 * box.height))
        tick.addLine(to: CGPoint(x: box.minX + 0.75 * box.width, y: box.minY + 0.33 * box.height))
        context.setStrokeColor(marker.tick)
        context.setLineWidth(0.13 * box.width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(tick)
        context.strokePath()
      } else {
        let line = marker.line, inner = box.insetBy(dx: line, dy: line)
        let innerRadius = max(0, radius - line)
        context.addPath(CGPath(roundedRect: inner, cornerWidth: innerRadius, cornerHeight: innerRadius, transform: nil))
        context.fillPath(using: .evenOdd)
      }
    }
  }

  /// A rounded chip behind each line's part of every run of inline code in `characters`.
  private func drawInlineCodeChips(
    in characters: NSRange, of textStorage: NSTextStorage, origin: NSPoint, context: CGContext
  ) {
    textStorage.enumerateAttribute(.inlineCodeChip, in: characters) { value, run, _ in
      guard let chip = value as? InlineCodeChip else { return }
      let paragraph = textStorage.attribute(.paragraphStyle, at: run.location, effectiveRange: nil) as? NSParagraphStyle
      let lineSpacing = paragraph?.lineSpacing ?? 0
      let glyphs = glyphRange(forCharacterRange: run, actualCharacterRange: nil)
      enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, lineGlyphs, _ in
        let part = NSIntersectionRange(lineGlyphs, glyphs)
        guard part.length > 0 else { return }
        let left = fragment.minX + self.location(forGlyphAt: part.location).x - chip.paddingX
        // The next glyph on the line starts past the kerning of the code's last character, which is the chip's padding.
        let right =
          part.upperBound < lineGlyphs.upperBound
          ? fragment.minX + self.location(forGlyphAt: part.upperBound).x : used.maxX + chip.paddingX
        // Whole pixels, so edges are crisp.
        let minX = (left + origin.x).rounded(), maxX = (right + origin.x).rounded()
        let minY = (used.minY + chip.insetY + origin.y).rounded()
        let maxY = (used.maxY - lineSpacing - chip.insetY + origin.y).rounded()
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard box.width > 0, box.height > 0 else { return }
        let radius = min(chip.cornerRadius, box.height / 2)
        context.saveGState()
        context.setFillColor(chip.fill)
        context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        context.restoreGState()
      }
    }
  }

  /// The table border, a line between rows and a line between the key and value columns.
  private func drawFrontMatter(
    in box: CGRect, rows: NSRange, keyColumnWidth: CGFloat, color: CGColor, origin: NSPoint, context: CGContext
  ) {
    context.setFillColor(color)
    strokeOutline(of: box, radius: frontMatterCornerRadius, color: color, context: context)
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
