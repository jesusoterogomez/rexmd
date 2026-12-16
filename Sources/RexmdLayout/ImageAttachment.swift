import AppKit

/// An image in the page, drawn at a size fixed when its text is built.
///
/// The image is resampled once, when the cell is made, into a bitmap of exactly its displayed size, and the source
/// image is not kept. Every draw copies that bitmap pixel for pixel, so drawing a tile never resamples or decodes.
final class ImageAttachmentCell: NSTextAttachmentCell {
  /// The tallest an image is drawn, in device pixels.
  static let maximumHeight: CGFloat = 9_000

  /// The image at its displayed size, in sRGB.
  let displayBitmap: CGImage
  /// The displayed size, in device pixels.
  private let size: CGSize

  /// The size an image of `natural` pixels is shown at, in device pixels: its natural size, one image pixel per
  /// point, scaled down, keeping its aspect ratio, to at most `maximumWidth` wide and `maximumHeight` tall, in
  /// whole pixels so edges are crisp.
  static func displaySize(natural: CGSize, pixelsPerPoint: CGFloat, maximumWidth: CGFloat) -> CGSize {
    var width = natural.width * pixelsPerPoint, height = natural.height * pixelsPerPoint
    if width > maximumWidth {
      height *= maximumWidth / width
      width = maximumWidth
    }
    if height > maximumHeight {
      width *= maximumHeight / height
      height = maximumHeight
    }
    return CGSize(width: max(1, width.rounded(.down)), height: max(1, height.rounded(.down)))
  }

  /// Shows `picture`, at any size, at `size` device pixels.
  init(picture: CGImage, size: CGSize) {
    self.size = size
    // Only a bitmap too large to allocate fails; drawing then scales the source instead.
    displayBitmap = Self.resample(picture, width: Int(size.width), height: Int(size.height)) ?? picture
    super.init()
  }

  /// Shows `picture` at the size `displaySize(natural:pixelsPerPoint:maximumWidth:)` gives for its pixel size.
  convenience init(picture: CGImage, pixelsPerPoint: CGFloat, maximumWidth: CGFloat) {
    let natural = CGSize(width: picture.width, height: picture.height)
    self.init(
      picture: picture, size: Self.displaySize(natural: natural, pixelsPerPoint: pixelsPerPoint, maximumWidth: maximumWidth))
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
    let isOneToOne = displayBitmap.width == Int(size.width) && displayBitmap.height == Int(size.height)
    context.interpolationQuality = isOneToOne ? .none : .high
    if graphics.isFlipped {
      // Core Graphics draws an image's top row at the rect's high y, which is the bottom in a y-down context,
      // so flip around the frame to draw it upright.
      context.translateBy(x: 0, y: frame.maxY)
      context.scaleBy(x: 1, y: -1)
      context.draw(displayBitmap, in: CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.height))
    } else {
      context.draw(displayBitmap, in: frame)
    }
  }

  /// `picture` scaled to `width` x `height` pixels with high-quality interpolation, or `nil` when no bitmap of that
  /// size can be made.
  private static func resample(_ picture: CGImage, width: Int, height: Int) -> CGImage? {
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.interpolationQuality = .high
    context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
