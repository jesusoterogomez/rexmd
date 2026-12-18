import AppKit

/// Where a wide code block's code shows on the page, for sliding it sideways as a picture of its own instead of
/// drawing the page's tiles again for every step.
public struct CodeSlideStrip: Equatable, Sendable {
  /// The page rect in which the code shows: the block's column inside its padding, across the block's rows, in whole
  /// pixels. Nothing else in it moves when the code does but the sideways indicator.
  public let rect: CGRect
  /// How far the code scrolls, in pixels.
  public let rangePx: Int

  /// The width of the code at every offset side by side: what the strip shows at offset `o` is columns `o` to
  /// `o + rect.width` of it.
  public var totalWidthPx: Int { Int(rect.width) + rangePx }
}

extension Page {
  /// Code block `index`'s strip; nil for a block that fits its box, a diagram (`diagramSlideSource`), or one not laid
  /// out yet.
  public func codeSlideStrip(_ index: Int) -> CodeSlideStrip? {
    guard codeBoxes.indices.contains(index), codeBoxes[index].diagram == nil, let box = codeBoxRect(index) else {
      return nil
    }
    let range = Int(codeScrollRange(of: codeBoxes[index]))
    let clip = codeClip(of: codeBoxes[index])
    guard range > 0, clip.maxX > clip.minX, box.height > 0 else { return nil }
    let rect = CGRect(
      x: typography.contentX + clip.minX, y: box.minY, width: clip.maxX - clip.minX, height: box.height)
    return CodeSlideStrip(rect: rect, rangePx: range)
  }

  /// Draws columns `columns` of code block `index`'s code at every offset side by side (`CodeSlideStrip.totalWidthPx`),
  /// page rows `rows`, into `context`, whose user space has its origin at the top-left corner of a picture
  /// `columns.count` by `rows.count` pixels with y growing downward. Pixel for pixel what the tiles show in the strip
  /// at each offset, but for the sideways indicator, which is left out. Columns before the code's first or after its
  /// last, where the block shows while stretched past an end, are the block's own background: the column of its
  /// padding just beside the strip on that side, row by row. The block's offset is as it was afterwards. Draws nothing
  /// unless `columns` is at least as wide as the strip.
  public func drawCodeSlide(_ index: Int, columns: Range<Int>, rows: Range<Int>, in context: CGContext) {
    guard let strip = codeSlideStrip(index), !rows.isEmpty else { return }
    let width = Int(strip.rect.width)
    guard columns.count >= width else { return }
    let savedOffset = codeOffsetPoints[index], savedIndicator = codeIndicator
    codeIndicator = nil
    defer {
      codeOffsetPoints[index] = savedOffset
      codeIndicator = savedIndicator
    }
    let rect = CGRect(x: Int(strip.rect.minX), y: rows.lowerBound, width: width, height: rows.count)
    // The strip at offset `o` shows columns `o..<o + width`: drawn at each offset in turn, the last one no further
    // than the range or the picture's right edge.
    let code = max(columns.lowerBound, 0)..<max(min(columns.upperBound, strip.totalWidthPx), 0)
    var next = code.lowerBound
    while next < code.upperBound {
      let offset = max(0, min(next, strip.rangePx, code.upperBound - width))
      codeOffsetPoints[index] = Double(offset) / Double(typography.unit)
      context.saveGState()
      context.translateBy(x: CGFloat(offset - columns.lowerBound), y: 0)
      draw(rect: rect, in: context)
      context.restoreGState()
      if offset + width >= code.upperBound { break }
      next = offset + width
    }
    // The margins, over anything the strips above drew past the code's ends.
    if columns.lowerBound < 0 {
      drawPaddingColumn(atX: Int(strip.rect.minX) - 1, rows: rows, across: 0..<(-columns.lowerBound), in: context)
    }
    if columns.upperBound > strip.totalWidthPx {
      let start = max(strip.totalWidthPx - columns.lowerBound, 0)
      drawPaddingColumn(atX: Int(strip.rect.maxX), rows: rows, across: start..<columns.count, in: context)
    }
  }

  /// Draws page column `x`, rows `rows`, stretched across picture columns `across` of `context` (as `drawCodeSlide`
  /// sets it up).
  private func drawPaddingColumn(atX x: Int, rows: Range<Int>, across: Range<Int>, in context: CGContext) {
    guard !across.isEmpty,
      let column = CGContext(
        data: nil, width: 1, height: rows.count, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    column.translateBy(x: 0, y: CGFloat(rows.count))
    column.scaleBy(x: 1, y: -1)
    draw(rect: CGRect(x: x, y: rows.lowerBound, width: 1, height: rows.count), in: column)
    guard let image = column.makeImage() else { return }
    context.saveGState()
    context.interpolationQuality = .none
    // `context` has y growing downward: flipped back so the column lands upright.
    context.translateBy(x: 0, y: CGFloat(rows.count))
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: across.lowerBound, y: 0, width: across.count, height: rows.count))
    context.restoreGState()
  }
}
