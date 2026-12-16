import AppKit
import ImageIO

/// An image provider that decodes an image straight at the size it is shown, which for a large image costs far
/// less time and memory than decoding it whole and scaling it down afterwards.
protocol SizingImageProviding: ImageProviding {
  /// The image `source` names, decoded at the size, in pixels, that `displaySize` returns for its natural size in
  /// pixels (orientation applied), or as close above it as the decoder allows.
  func image(source: String, sizedBy displaySize: (CGSize) -> CGSize) -> CGImage?
}

/// Loads the images a Markdown file shows from local files.
///
/// Any local image file the user can read may be loaded, including absolute paths, `file:` URLs and paths that
/// leave the Markdown file's folder with `..`. Nothing is fetched from the network: `http`, `https` and `data`
/// sources yield no image.
///
/// A file declaring more than 100 megapixels yields no image, and is never decoded. Others are decoded with their
/// EXIF orientation applied, scaled down as they are decoded so that neither side exceeds 10,000 pixels, or the
/// displayed size when the page asks for it.
public final class FileImageProvider: SizingImageProviding {
  /// The most pixels an image file may declare.
  static let maximumPixelCount = 100_000_000.0
  /// The longest side, in pixels, an image is decoded at.
  static let maximumSide: CGFloat = 10_000

  private let baseDirectory: URL

  /// `baseDirectory` is the Markdown file's folder; relative sources are resolved against it.
  public init(baseDirectory: URL) {
    self.baseDirectory = baseDirectory
  }

  /// PNG, JPEG and the first frame of a GIF through ImageIO; SVG through `NSImage`, rasterised at one pixel per
  /// point. `nil` for http(s) and data URLs, for files that are missing, unreadable or cannot be decoded, and for
  /// files over the size limit.
  public func image(source: String) -> CGImage? {
    image(source: source) { $0 }
  }

  func image(source: String, sizedBy displaySize: (CGSize) -> CGSize) -> CGImage? {
    guard let url = fileURL(for: source) else { return nil }
    return url.pathExtension.lowercased() == "svg"
      ? svgImage(at: url, sizedBy: displaySize) : rasterImage(at: url, sizedBy: displaySize)
  }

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

  /// Reads the size from the file's header, then decodes the first image once, already scaled down.
  private func rasterImage(at url: URL, sizedBy displaySize: (CGSize) -> CGSize) -> CGImage? {
    guard
      let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, Double(width) * Double(height) <= Self.maximumPixelCount
    else { return nil }
    // Orientations 5 to 8 turn the image a quarter, swapping its sides.
    let turned = ((properties[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
    let natural = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    let target = displaySize(natural)
    let longest = min(max(target.width, target.height).rounded(.up), max(natural.width, natural.height), Self.maximumSide)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(1, longest),
    ]
    return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
  }

  /// The SVG at `url` rasterised at the size asked for, where its natural size is one pixel per point, and scaled
  /// down to the size limit. `NSImage.cgImage(forProposedRect:context:hints:)` would use the screen's scale instead.
  private func svgImage(at url: URL, sizedBy displaySize: (CGSize) -> CGSize) -> CGImage? {
    guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
    let target = displaySize(image.size)
    guard target.width > 0, target.height > 0 else { return nil }
    let fit = min(1, Self.maximumSide / max(target.width, target.height))
    let width = Int((target.width * fit).rounded(.up)), height = Int((target.height * fit).rounded(.up))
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
