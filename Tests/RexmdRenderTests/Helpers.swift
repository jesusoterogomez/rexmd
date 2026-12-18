import CoreGraphics
import Foundation
import ImageIO
import RexmdDocument
// Testable only for `ImageAttachmentCell.waitForStartedDecodes()` and `OnceWaiter`, internal test hooks.
@testable import RexmdLayout
import RexmdRender
import RexmdTerminal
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
///
/// Waits on the results themselves, not on a clock: tests share the main thread, and a result that reaches the page
/// through the main queue waits behind every main-actor job queued before it, so a deadline could pass first. Give the
/// tests that call it a `.timeLimit`, so a lost callback fails the test instead of hanging the run.
@MainActor func settledSamplePage(theme: Theme, widthPx: Int = 1200) async throws -> Page {
  let page = try samplePage(theme: theme, widthPx: widthPx)
  let highlights = HighlightArrival()
  // Set before anything can arrive: tokens reach the page through the main queue, which this function holds until it
  // first awaits.
  page.onHighlightsReady = { highlights.arrive() }
  page.ensureLayout(throughY: .infinity)
  page.draw(rect: CGRect(x: 0, y: 0, width: widthPx, height: page.heightPx), in: bitmap(width: widthPx, height: 1))
  await ImageAttachmentCell.waitForStartedDecodes()
  if page.takeReadyImageRects().isEmpty { Issue.record("sample.md's image was not ready once its decode finished") }
  await highlights.wait()
  while !page.applyPendingHighlights().isEmpty {}
  return page
}

/// Whether a page's highlight tokens have arrived, and a task waiting for them.
@MainActor final class HighlightArrival {
  private var arrived = false
  private var endWait: (@Sendable () -> Void)?

  /// Called from `onHighlightsReady`, which may be called more than once.
  func arrive() {
    arrived = true
    endWait?()
    endWait = nil
  }

  /// Returns once `arrive()` has been called, at once if it already has. A cancelled task (the test's `.timeLimit`
  /// running out) returns too, recording an issue.
  func wait() async {
    guard !arrived else { return }
    let arrivedInTime = await OnceWaiter.wait { end in endWait = end }
    if !arrivedInTime { Issue.record("the page's highlight tokens never arrived") }
  }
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

/// The pixels of `image`, drawn unscaled into an sRGB RGBA bitmap: premultiplied, top row first.
func pixels(of image: CGImage) -> Pixels {
  let context = unflippedBitmap(width: image.width, height: image.height)
  context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
  return Pixels(width: image.width, height: image.height, bytes: bytes(of: context))
}

/// The colour of the pixel `x` from the left and `y` from the top of `image`.
func pixel(_ image: CGImage, x: Int, y: Int) -> RGB {
  let offset = (y * image.width + x) * 4, bytes = pixels(of: image).bytes
  return RGB(r: bytes[offset], g: bytes[offset + 1], b: bytes[offset + 2])
}

/// Tile `index` of `page`, drawn by `TileRasterizer`.
@MainActor func tile(_ page: Page, _ index: Int, widthPx: Int = 1200) -> Pixels {
  var bytes = [UInt8](repeating: 0, count: widthPx * TileRasterizer.tileHeightPx * 4)
  bytes.withUnsafeMutableBytes {
    TileRasterizer.draw(page: page, index: index, widthPx: widthPx, into: $0.baseAddress!)
  }
  return Pixels(width: widthPx, height: TileRasterizer.tileHeightPx, bytes: bytes)
}

/// Where the reference images for the running macOS are: `referencesFolder(in:macOS:)` for its major version.
let referencesDirectory = referencesFolder(
  in: fixturesDirectory.appendingPathComponent("references"),
  macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)

/// The folder in `base` (`Tests/Fixtures/references`) with the reference images for macOS `major`.
///
/// Each major version of macOS draws text a little differently: the same page differs from one to the next in a few
/// dozen pixels along the edges of some glyphs. So each has references of its own, compared just as strictly. Those in
/// `base` itself were drawn on the version its `macos-version` file names; those of any other version are in
/// `base/macos-<major>` (CI's runner is on a newer macOS than development is, at times).
func referencesFolder(in base: URL, macOS major: Int) -> URL {
  let recorded = (try? String(contentsOf: base.appendingPathComponent("macos-version"), encoding: .utf8))
    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  return recorded == major ? base : base.appendingPathComponent("macos-\(major)")
}

/// Whether `REXMD_RECORD=1` is set, so reference images are written rather than compared.
var isRecordingReferences: Bool { ProcessInfo.processInfo.environment["REXMD_RECORD"] == "1" }

/// The names of reference images `<prefix><n>.png` in `directory` with an `n` of `tileCount` or more: references for
/// tiles a page no longer has. Sorted by `n`.
func staleReferences(in directory: URL, prefix: String, tileCount: Int) throws -> [String] {
  // A macOS with no references yet has no folder: nothing is stale, and every reference is missing.
  guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
  let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
  let stale = names.compactMap { name -> (Int, String)? in
    guard name.hasPrefix(prefix), name.hasSuffix(".png") else { return nil }
    // `Int` rejects anything but digits, so `<prefix><n>.actual.png` is not a reference.
    guard let index = Int(name.dropFirst(prefix.count).dropLast(".png".count)), index >= tileCount else { return nil }
    return (index, name)
  }
  return stale.sorted { $0.0 < $1.0 }.map(\.1)
}

/// Checks that `pixels` match the reference image `name` in `directory` within `tolerance` in every channel. On a
/// mismatch, writes `pixels` beside the reference as `<name>.actual.png`; on a match, deletes a `<name>.actual.png`
/// left by an earlier mismatch.
///
/// With `REXMD_RECORD=1` in the environment, writes `pixels` as the reference instead, and records an issue so a run
/// with the variable left set cannot pass.
func expectMatchesReference(
  _ pixels: Pixels, _ name: String, tolerance: Int, in directory: URL = referencesDirectory,
  sourceLocation: SourceLocation = #_sourceLocation
) throws {
  let url = directory.appendingPathComponent(name)
  let actual = url.deletingPathExtension().appendingPathExtension("actual.png")
  if isRecordingReferences {
    try writePNG(pixels, to: url)
    try removeIfPresent(actual)
    Issue.record("Recorded \(url.path); unset REXMD_RECORD and run again", sourceLocation: sourceLocation)
    return
  }
  guard FileManager.default.fileExists(atPath: url.path) else {
    try writePNG(pixels, to: actual)
    let advice = "run the test with REXMD_RECORD=1 to record it, or, for a macOS you do not run, look at the drawing CI "
      + "keeps and copy it there"
    Issue.record(
      "Reference \(url.path) is missing; the drawing is at \(actual.path). \(advice)", sourceLocation: sourceLocation)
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
    guard differing > 0 else {
      try removeIfPresent(actual)
      return
    }
    mismatch = "\(differing) channels of \(name) differ by more than \(tolerance); the largest difference is \(largest)"
  }
  try writePNG(pixels, to: actual)
  Issue.record(
    "\(mismatch). The drawing is at \(actual.path); if the change is intended, run again with REXMD_RECORD=1",
    sourceLocation: sourceLocation)
}

/// Deletes the file at `url` when there is one.
func removeIfPresent(_ url: URL) throws {
  guard FileManager.default.fileExists(atPath: url.path) else { return }
  try FileManager.default.removeItem(at: url)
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
