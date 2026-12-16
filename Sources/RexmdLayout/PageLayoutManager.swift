import AppKit

extension NSAttributedString.Key {
  /// `[BlockDecoration]`, outermost block first, over the characters of every decorated block.
  static let blockDecorations = NSAttributedString.Key("rexmd.blockDecorations")
}

/// Something drawn behind a block's text: a code box, a quote bar, an alert's bar and tint, a rule line
/// or the front-matter table border.
final class BlockDecoration: NSObject {
  enum Style {
    case codeBox(fill: CGColor)
    case quoteBar(CGColor)
    case alert(bar: CGColor, tint: CGColor)
    case rule(CGColor)
    /// `keyColumnWidth` is measured from the block's left edge to the line between keys and values.
    case frontMatter(border: CGColor, keyColumnWidth: CGFloat)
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

/// A layout manager that draws block decorations under the text.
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
    }
    // Inline backgrounds, such as inline code, go over the block decorations.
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
    case .codeBox(let fill):
      context.setFillColor(fill)
      context.addPath(
        CGPath(roundedRect: box, cornerWidth: codeCornerRadius, cornerHeight: codeCornerRadius, transform: nil))
      context.fillPath()
    case .quoteBar(let color):
      context.setFillColor(color)
      context.fill(CGRect(x: box.minX, y: box.minY, width: barWidth, height: box.height))
    case .alert(let bar, let tint):
      context.setFillColor(tint)
      context.fill(box)
      context.setFillColor(bar)
      context.fill(CGRect(x: box.minX, y: box.minY, width: barWidth, height: box.height))
    case .rule(let color):
      let y = ((box.minY + box.maxY - ruleThickness) / 2).rounded()
      context.setFillColor(color)
      context.fill(CGRect(x: box.minX, y: y, width: box.width, height: ruleThickness))
    case .frontMatter(let border, let keyColumnWidth):
      drawFrontMatter(in: box, rows: range, keyColumnWidth: keyColumnWidth, color: border, origin: origin, context: context)
    }
  }

  /// The table border, a line between rows and a line between the key and value columns.
  private func drawFrontMatter(
    in box: CGRect, rows: NSRange, keyColumnWidth: CGFloat, color: CGColor, origin: NSPoint, context: CGContext
  ) {
    context.setStrokeColor(color)
    context.setFillColor(color)
    context.setLineWidth(hairline)
    let outline = box.insetBy(dx: hairline / 2, dy: hairline / 2)
    context.addPath(
      CGPath(
        roundedRect: outline, cornerWidth: frontMatterCornerRadius, cornerHeight: frontMatterCornerRadius,
        transform: nil))
    context.strokePath()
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
