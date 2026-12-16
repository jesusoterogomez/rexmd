import CoreGraphics
import Foundation
import ImageIO
import RexmdDocument
import RexmdLayout
import RexmdRender
import Testing
import UniformTypeIdentifiers

/// The URL of `Tests/Fixtures`, found from this file's location.
let fixturesDirectory = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appendingPathComponent("Fixtures")

/// A preview page of `Tests/Fixtures/sample.md` at scale 2, with its images loaded from `Tests/Fixtures`.
@MainActor func samplePage(theme: Theme, widthPx: Int = 1200) throws -> Page {
  let markdown = try Data(contentsOf: fixturesDirectory.appendingPathComponent("sample.md"))
  return Page(
    preview: parseMarkdown(markdown), theme: theme, metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1),
    images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
}

/// `samplePage(theme:widthPx:)` laid out whole and drawn once, which starts decoding its image, then returned once its
/// image is ready and its code block's colours are applied, so drawing it again gives its final pixels.
@MainActor func settledSamplePage(theme: Theme, widthPx: Int = 1200) async throws -> Page {
  let page = try samplePage(theme: theme, widthPx: widthPx)
  let arrived = Arrivals()
  page.onImagesReady = { arrived.images = true }
  page.onHighlightsReady = { arrived.highlights = true }
  page.ensureLayout(throughY: .infinity)
  page.draw(rect: CGRect(x: 0, y: 0, width: widthPx, height: page.heightPx), in: bitmap(width: widthPx, height: 1))
  let settled = await waitUntil { arrived.images && arrived.highlights }
  if !settled { Issue.record("sample.md's image or highlights were not ready within 10 seconds") }
  while !page.applyPendingHighlights().isEmpty {}
  _ = page.takeReadyImageRects()
  return page
}

/// Which of a page's asynchronous results have arrived.
@MainActor final class Arrivals {
  var images = false
  var highlights = false
}

/// Waits, up to 10 seconds, until `condition` holds, letting the main queue run meanwhile. Returns whether it held.
@MainActor func waitUntil(_ condition: () -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + .seconds(10)
  while !condition() {
    guard ContinuousClock.now < deadline else { return false }
    try? await Task.sleep(for: .milliseconds(2))
  }
  return true
}

/// An sRGB RGBA bitmap, top row first in memory, with CoreGraphics' own user space: y increasing upward.
func unflippedBitmap(width: Int, height: Int) -> CGContext {
  CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// An RGBA bitmap whose user space has its origin at the top-left corner and y increasing downward,
/// as `Page.draw(rect:in:)` expects. Text is antialiased without font smoothing, as `TileRasterizer` draws it, so the
/// user's font-smoothing preference does not change the pixels.
func bitmap(width: Int, height: Int) -> CGContext {
  let context = unflippedBitmap(width: width, height: height)
  context.setAllowsFontSmoothing(false)
  context.setShouldSmoothFonts(false)
  context.setAllowsAntialiasing(true)
  context.setShouldAntialias(true)
  context.translateBy(x: 0, y: CGFloat(height))
  context.scaleBy(x: 1, y: -1)
  return context
}

/// The pixel bytes of `context`, made by `bitmap(width:height:)`, top row first.
func bytes(of context: CGContext) -> [UInt8] {
  let count = context.bytesPerRow * context.height
  return [UInt8](UnsafeRawBufferPointer(start: context.data, count: count))
}

/// RGBA pixels, top row first, four bytes per pixel.
struct Pixels: Equatable {
  var width: Int
  var height: Int
  var bytes: [UInt8]
}

/// Tile `index` of `page`, drawn by `TileRasterizer`.
@MainActor func tile(_ page: Page, _ index: Int, widthPx: Int = 1200) -> Pixels {
  var bytes = [UInt8](repeating: 0, count: widthPx * TileRasterizer.tileHeightPx * 4)
  bytes.withUnsafeMutableBytes {
    TileRasterizer.draw(page: page, index: index, widthPx: widthPx, into: $0.baseAddress!)
  }
  return Pixels(width: widthPx, height: TileRasterizer.tileHeightPx, bytes: bytes)
}

/// The URL of the reference image `name`, in `Tests/Fixtures/references`.
func reference(_ name: String) -> URL {
  fixturesDirectory.appendingPathComponent("references").appendingPathComponent(name)
}

/// Checks that `pixels` match the reference image `name` within `tolerance` in every channel. On a mismatch, writes
/// `pixels` beside the reference as `<name>.actual.png`.
///
/// With `REXMD_RECORD=1` in the environment, writes `pixels` as the reference instead, and records an issue so a run
/// with the variable left set cannot pass.
func expectMatchesReference(
  _ pixels: Pixels, _ name: String, tolerance: Int, sourceLocation: SourceLocation = #_sourceLocation
) throws {
  let url = reference(name)
  if ProcessInfo.processInfo.environment["REXMD_RECORD"] == "1" {
    try writePNG(pixels, to: url)
    Issue.record("Recorded \(url.path); unset REXMD_RECORD and run again", sourceLocation: sourceLocation)
    return
  }
  guard FileManager.default.fileExists(atPath: url.path) else {
    Issue.record(
      "Reference \(url.path) is missing; run the test with REXMD_RECORD=1 to record it", sourceLocation: sourceLocation)
    return
  }
  let expected = try readPNG(url)
  let mismatch: String
  if expected.width != pixels.width || expected.height != pixels.height {
    mismatch = "\(name) is \(expected.width)x\(expected.height) px; the drawing is \(pixels.width)x\(pixels.height) px"
  } else {
    var differing = 0, largest = 0
    for (a, b) in zip(expected.bytes, pixels.bytes) {
      let difference = abs(Int(a) - Int(b))
      if difference > tolerance { differing += 1 }
      largest = max(largest, difference)
    }
    guard differing > 0 else { return }
    mismatch = "\(differing) channels of \(name) differ by more than \(tolerance); the largest difference is \(largest)"
  }
  let actual = url.deletingPathExtension().appendingPathExtension("actual.png")
  try writePNG(pixels, to: actual)
  Issue.record(
    "\(mismatch). The drawing is at \(actual.path); if the change is intended, run again with REXMD_RECORD=1",
    sourceLocation: sourceLocation)
}

struct ReferenceImageError: Error, CustomStringConvertible {
  var description: String
}

/// Writes `pixels` as an sRGB PNG at `url`, creating its folder.
func writePNG(_ pixels: Pixels, to url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let data = Data(pixels.bytes) as CFData
  guard let provider = CGDataProvider(data: data),
    let image = CGImage(
      width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixels.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
  else { throw ReferenceImageError(description: "could not encode \(url.path)") }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else {
    throw ReferenceImageError(description: "could not write \(url.path)")
  }
}

/// The PNG at `url` as sRGB RGBA pixels.
func readPNG(_ url: URL) throws -> Pixels {
  guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { throw ReferenceImageError(description: "could not read \(url.path)") }
  // Unflipped, so the image's top row lands first in memory.
  let context = unflippedBitmap(width: image.width, height: image.height)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return Pixels(width: image.width, height: image.height, bytes: bytes(of: context))
}
