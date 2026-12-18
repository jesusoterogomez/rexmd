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
  /// at each offset, but for the sideways indicator, which is left out. The block's offset is as it was afterwards.
  /// Draws nothing unless `columns` is at least as wide as the strip and within the code's total width.
  public func drawCodeSlide(_ index: Int, columns: Range<Int>, rows: Range<Int>, in context: CGContext) {
    guard let strip = codeSlideStrip(index), !rows.isEmpty else { return }
    let width = Int(strip.rect.width)
    guard columns.lowerBound >= 0, columns.count >= width, columns.upperBound <= strip.totalWidthPx else { return }
    let savedOffset = codeOffsetPoints[index], savedIndicator = codeIndicator
    codeIndicator = nil
    defer {
      codeOffsetPoints[index] = savedOffset
      codeIndicator = savedIndicator
    }
    let rect = CGRect(x: Int(strip.rect.minX), y: rows.lowerBound, width: width, height: rows.count)
    // The strip at offset `o` shows columns `o..<o + width`: drawn at each offset in turn, the last one no further
    // than the range or the picture's right edge.
    var next = columns.lowerBound
    while next < columns.upperBound {
      let offset = max(0, min(next, strip.rangePx, columns.upperBound - width))
      codeOffsetPoints[index] = Double(offset) / Double(typography.unit)
      context.saveGState()
      context.translateBy(x: CGFloat(offset - columns.lowerBound), y: 0)
      draw(rect: rect, in: context)
      context.restoreGState()
      if offset + width >= columns.upperBound { break }
      next = offset + width
    }
  }
}
