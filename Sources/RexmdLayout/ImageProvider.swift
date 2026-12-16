import AppKit
import ImageIO

/// Loads the images a Markdown file shows from local files.
public final class FileImageProvider: ImageProviding {
  private let baseDirectory: URL

  /// `baseDirectory` is the Markdown file's folder; relative sources are resolved against it.
  public init(baseDirectory: URL) {
    self.baseDirectory = baseDirectory
  }

  /// PNG, JPEG and the first frame of a GIF through ImageIO; SVG through `NSImage`, rasterised at one pixel per
  /// point. `nil` for http(s) and other non-file URLs, and for files that are missing or cannot be decoded.
  public func image(source: String) -> CGImage? {
    guard let url = fileURL(for: source), FileManager.default.isReadableFile(atPath: url.path) else { return nil }
    if url.pathExtension.lowercased() == "svg" { return svgImage(at: url) }
    guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
  }

  /// The longest side, in pixels, an SVG is rasterised at; a larger one is scaled down to it.
  private static let largestSVGSide: CGFloat = 10_000

  /// The SVG at `url` rasterised at one pixel per point, the size the page treats every image's pixels as.
  /// `NSImage.cgImage(forProposedRect:context:hints:)` would use the screen's scale instead.
  private func svgImage(at url: URL) -> CGImage? {
    guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { return nil }
    let fit = min(1, Self.largestSVGSide / max(image.size.width, image.size.height))
    let width = Int((image.size.width * fit).rounded(.up)), height = Int((image.size.height * fit).rounded(.up))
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

  /// The file `source` names: a `file:` URL, an absolute path, or a path relative to the base directory.
  private func fileURL(for source: String) -> URL? {
    if let url = URL(string: source), let scheme = url.scheme {
      return scheme.lowercased() == "file" ? url : nil
    }
    let path = source.removingPercentEncoding ?? source
    guard !path.isEmpty else { return nil }
    return path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseDirectory.appendingPathComponent(path)
  }
}
