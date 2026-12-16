import AppKit

/// An image in the page, drawn at a size fixed when its text is built.
final class ImageAttachmentCell: NSTextAttachmentCell {
  /// The tallest an image is drawn, in device pixels.
  static let maximumHeight: CGFloat = 9_000

  private let picture: CGImage
  private let size: CGSize

  /// Sizes `picture` at its natural size, one image pixel per point, then scales it down, keeping its aspect
  /// ratio, to at most `maximumWidth` wide and `maximumHeight` tall. Sizes are in device pixels.
  init(picture: CGImage, pixelsPerPoint: CGFloat, maximumWidth: CGFloat) {
    self.picture = picture
    var width = CGFloat(picture.width) * pixelsPerPoint, height = CGFloat(picture.height) * pixelsPerPoint
    if width > maximumWidth {
      height *= maximumWidth / width
      width = maximumWidth
    }
    if height > Self.maximumHeight {
      width *= Self.maximumHeight / height
      height = Self.maximumHeight
    }
    // Whole pixels, so edges are crisp.
    size = CGSize(width: max(1, width.rounded(.down)), height: max(1, height.rounded(.down)))
    super.init()
  }

  required init(coder: NSCoder) {
    fatalError("ImageAttachmentCell is not archived")
  }

  override func cellSize() -> NSSize { size }

  override func cellBaselineOffset() -> NSPoint { .zero }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
    guard let graphics = NSGraphicsContext.current else { return }
    let context = graphics.cgContext
    let frame = CGRect(origin: CGPoint(x: cellFrame.minX.rounded(), y: cellFrame.minY.rounded()), size: size)
    context.saveGState()
    defer { context.restoreGState() }
    context.interpolationQuality = .high
    if graphics.isFlipped {
      // Core Graphics draws an image's top row at the rect's high y, which is the bottom in a y-down context,
      // so flip around the frame to draw it upright.
      context.translateBy(x: 0, y: frame.maxY)
      context.scaleBy(x: 1, y: -1)
      context.draw(picture, in: CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.height))
    } else {
      context.draw(picture, in: frame)
    }
  }
}
