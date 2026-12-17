import AppKit

/// An image in the page, at a size fixed when its text is built and decoded only once it is first drawn.
///
/// Building the cell costs no decoding: its size comes from the image file's header. The first `draw` starts the
/// decode on a background queue, which also resamples the image into an sRGB bitmap of exactly the displayed size.
/// Until that bitmap is ready the cell draws a placeholder, a `codeBackground` fill of its frame; if the decode
/// fails it draws the alt text in `muted` instead. A ready bitmap is copied pixel for pixel, so drawing never
/// decodes or resamples on the main actor, and an image never drawn is never decoded.
final class ImageAttachmentCell: NSTextAttachmentCell {
  /// The tallest an image is drawn, in device pixels.
  static let maximumHeight: CGFloat = 9_000

  /// Decodes the images of every page, one at a time, in the order they are first drawn.
  private static let queue = DispatchQueue(label: "rexmd.images", qos: .userInitiated)

  private enum DecodeState {
    /// Not drawn yet, so not decoded.
    case waiting
    case decoding
    case ready(CGImage)
    case failed
  }

  private var decodeState = DecodeState.waiting
  /// Called on the main actor when the decode has finished, with a bitmap or without one.
  var onFinished: (@MainActor () -> Void)?

  /// The displayed size, in device pixels.
  private let size: CGSize
  private let placeholder: CGColor
  /// Drawn when the decode yields no image.
  private let alt: NSAttributedString
  /// Decodes the image; dropped once the decode starts, so whatever it holds is released with it.
  private var decode: (@Sendable () -> CGImage?)?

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

  /// Shows the image `decode` returns, at any size, at `size` device pixels. `decode` runs on a background queue
  /// the first time the cell is drawn.
  init(size: CGSize, placeholder: CGColor, alt: NSAttributedString, decode: @escaping @Sendable () -> CGImage?) {
    self.size = size
    self.placeholder = placeholder
    self.alt = alt
    self.decode = decode
    super.init()
  }

  required init(coder: NSCoder) {
    fatalError("ImageAttachmentCell is not archived")
  }

  /// Returns once every decode started before the call has finished and its result has reached its cell, for tests.
  ///
  /// The queue decodes one image at a time, in order, and each decode queues its hand-back on the main queue before
  /// the next starts. A block queued behind them on the decode queue that queues a hop to the main queue therefore
  /// runs after all of those hand-backs, however long the main thread is busy meanwhile; no clock is involved.
  static func waitForStartedDecodes() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      queue.async { DispatchQueue.main.async { done.resume() } }
    }
  }

  /// Whether the decode has started and not finished.
  var isDecoding: Bool {
    if case .decoding = decodeState { return true }
    return false
  }

  /// The bitmap drawn, once it is ready.
  var readyBitmap: CGImage? {
    if case .ready(let bitmap) = decodeState { return bitmap }
    return nil
  }

  override func cellSize() -> NSSize { size }

  override func cellBaselineOffset() -> NSPoint { .zero }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
    guard let graphics = NSGraphicsContext.current else { return }
    let context = graphics.cgContext
    let frame = CGRect(origin: CGPoint(x: cellFrame.minX.rounded(), y: cellFrame.minY.rounded()), size: size)
    context.saveGState()
    defer { context.restoreGState() }
    switch decodeState {
    case .ready(let bitmap):
      context.interpolationQuality = .none
      if graphics.isFlipped {
        // Core Graphics draws an image's top row at the rect's high y, which is the bottom in a y-down context,
        // so flip around the frame to draw it upright.
        context.translateBy(x: 0, y: frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(bitmap, in: CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.height))
      } else {
        context.draw(bitmap, in: frame)
      }
    case .failed:
      context.clip(to: frame)
      alt.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    case .waiting, .decoding:
      startDecoding()
      context.setFillColor(placeholder)
      context.fill(frame)
    }
  }

  /// Starts the decode, once; later calls do nothing.
  private func startDecoding() {
    guard let decode else { return }
    self.decode = nil
    decodeState = .decoding
    let width = Int(size.width), height = Int(size.height)
    // Weak, so a cell freed before its decode finishes is simply not told.
    let finish: @MainActor (CGImage?) -> Void = { [weak self] bitmap in self?.finish(bitmap) }
    Self.queue.async {
      let bitmap = decode().flatMap { Self.resample($0, width: width, height: height) }
      DispatchQueue.main.async { finish(bitmap) }
    }
  }

  private func finish(_ bitmap: CGImage?) {
    decodeState = bitmap.map { .ready($0) } ?? .failed
    onFinished?()
  }

  /// `picture` scaled to `width` x `height` pixels in sRGB with high-quality interpolation, or `nil` when no bitmap
  /// of that size can be made.
  private nonisolated static func resample(_ picture: CGImage, width: Int, height: Int) -> CGImage? {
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
