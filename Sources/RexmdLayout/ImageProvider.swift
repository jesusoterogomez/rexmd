import AppKit
import ImageIO

/// An image provider that reports an image's size without decoding it, and decodes it straight at the size it is
/// shown. The page then lays images out without decoding them, and decodes each one only when it is first drawn,
/// at a fraction of the time and memory a whole large image would cost.
protocol SizingImageProviding: ImageProviding {
  /// The natural size, in pixels with orientation applied, of the image `source` names, read from the file's header
  /// without decoding it; `nil` when the source yields no image.
  func naturalSize(source: String) -> CGSize?
  /// The image `source` names, decoded at `pixelSize` or as close above it as the decoder allows, and never above its
  /// natural size. Called from a background queue.
  func image(source: String, pixelSize: CGSize) -> CGImage?
}

/// Loads the images a Markdown file shows from local files.
///
/// Any local image file the user can read may be loaded, including absolute paths, `file:` URLs and paths that
/// leave the Markdown file's folder with `..`. Nothing is fetched from the network: `http`, `https` and `data`
/// sources yield no image.
///
/// A file declaring more than 100 megapixels yields no image, and is never decoded. Others are decoded with their
/// EXIF orientation applied, scaled down as they are decoded so that neither side exceeds 10,000 pixels, or to the
/// displayed size when the page asks for it. An SVG is rasterised at no more than 16 megapixels.
public final class FileImageProvider: SizingImageProviding {
  /// The most pixels an image file may declare.
  static let maximumPixelCount = 100_000_000.0
  /// The longest side, in pixels, an image is decoded at.
  static let maximumSide: CGFloat = 10_000
  /// The most pixels an SVG is rasterised at.
  static let maximumSVGPixelCount: CGFloat = 16_000_000

  private let baseDirectory: URL

  /// `baseDirectory` is the Markdown file's folder; relative sources are resolved against it.
  public init(baseDirectory: URL) {
    self.baseDirectory = baseDirectory
  }

  /// PNG, JPEG and the first frame of a GIF through ImageIO; SVG through `NSImage`, rasterised at one pixel per
  /// point. `nil` for http(s) and data URLs, for files that are missing, unreadable or cannot be decoded, and for
  /// files over the size limit.
  public func image(source: String) -> CGImage? {
    image(source: source, pixelSize: nil)
  }

  func naturalSize(source: String) -> CGSize? {
    guard let url = fileURL(for: source) else { return nil }
    if Self.isSVG(url) { return svg(at: url)?.size }
    return raster(at: url)?.natural
  }

  func image(source: String, pixelSize: CGSize) -> CGImage? {
    image(source: source, pixelSize: Optional(pixelSize))
  }

  /// The image `source` names at `pixelSize`, or at its natural size when that is `nil`.
  private func image(source: String, pixelSize: CGSize?) -> CGImage? {
    guard let url = fileURL(for: source) else { return nil }
    if Self.isSVG(url) {
      guard let image = svg(at: url) else { return nil }
      return Self.rasterise(image, at: pixelSize ?? image.size)
    }
    guard let (imageSource, natural) = raster(at: url) else { return nil }
    let target = pixelSize ?? natural
    let longest = min(max(target.width, target.height).rounded(.up), max(natural.width, natural.height), Self.maximumSide)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, longest),
    ]
    return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
  }

  private static func isSVG(_ url: URL) -> Bool { url.pathExtension.lowercased() == "svg" }

  // MARK: Sources

  /// The readable file `source` names: a `file:` URL, an absolute path, or a path relative to the base directory.
  /// A `?query` or `#fragment` is ignored, and a percent-encoded name is tried as written before it is decoded.
  private func fileURL(for source: String) -> URL? {
    var path = Substring(source)
    if let scheme = Self.scheme(of: source) {
      switch scheme {
      case "http", "https", "data": return nil
      case "file":
        path = path.dropFirst("file:".count)
        // `file://host/path`: only the local host, written as an empty host or `localhost`.
        if path.hasPrefix("//") {
          path = path.dropFirst(2)
          if path.lowercased().hasPrefix("localhost/") { path = path.dropFirst("localhost".count) }
          guard path.hasPrefix("/") else { return nil }
        }
      default: break  // Another word before a colon, as in `a:b.png`, is part of a file name.
      }
    }
    if let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = path[..<end] }
    guard !path.isEmpty else { return nil }
    let written = String(path)
    let decoded = written.removingPercentEncoding.flatMap { $0 == written ? nil : $0 }
    for candidate in [written, decoded].compactMap({ $0 }) {
      let url = candidate.hasPrefix("/") ? URL(fileURLWithPath: candidate) : baseDirectory.appendingPathComponent(candidate)
      if FileManager.default.isReadableFile(atPath: url.path) { return url }
    }
    return nil
  }

  /// The lowercased URL scheme `source` starts with, such as `https` in `https://…`, or `nil` when it has none.
  private static func scheme(of source: String) -> String? {
    guard let colon = source.firstIndex(of: ":"), let first = source.first, first.isASCII, first.isLetter else {
      return nil
    }
    let name = source[..<colon]
    guard name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
    return name.lowercased()
  }

  // MARK: Decoding

  /// The image source at `url` and its natural size with orientation applied, read from the header only; `nil` when
  /// the file is not an image or declares more than the pixel limit.
  private func raster(at url: URL) -> (source: CGImageSource, natural: CGSize)? {
    guard
      let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, Double(width) * Double(height) <= Self.maximumPixelCount
    else { return nil }
    // Orientations 5 to 8 turn the image a quarter, swapping its sides.
    let turned = ((properties[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
    return (imageSource, turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
  }

  /// The SVG at `url`, whose size in points is its natural size in pixels.
  private func svg(at url: URL) -> NSImage? {
    guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
    return image
  }

  /// `image` rasterised at `target` pixels, scaled down to at most 10,000 pixels a side and 16 megapixels.
  /// `NSImage.cgImage(forProposedRect:context:hints:)` would use the screen's scale instead.
  private static func rasterise(_ image: NSImage, at target: CGSize) -> CGImage? {
    guard target.width > 0, target.height > 0 else { return nil }
    let fit = min(
      1, maximumSide / max(target.width, target.height), (maximumSVGPixelCount / (target.width * target.height)).squareRoot())
    let width = max(1, Int((target.width * fit).rounded(.down))), height = max(1, Int((target.height * fit).rounded(.down)))
    guard
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }
}
