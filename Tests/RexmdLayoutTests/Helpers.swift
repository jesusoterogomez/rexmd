import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing

/// The URL of `Tests/Fixtures`, found from this file's location so every test target can use it.
let fixturesDirectory = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appendingPathComponent("Fixtures")

/// The repository's vendored `mermaid.min.js`, which the binary itself never looks for.
let vendoredMermaid = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()
  .appendingPathComponent("Sources/RexmdLayout/Resources/mermaid.min.js")

/// The URL of `Tests/Fixtures/<name>`.
func fixture(_ name: String) -> URL {
  fixturesDirectory.appendingPathComponent(name)
}

/// The URL of `Tests/Fixtures/large.md`, written by `scripts/make-large-fixture.sh` first if it is missing.
func largeFixture() throws -> URL {
  let url = fixture("large.md")
  if !FileManager.default.fileExists(atPath: url.path) {
    let script = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("scripts/make-large-fixture.sh")
    let process = try Process.run(script, arguments: [])
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw FixtureError("\(script.path) exited with status \(process.terminationStatus); large.md was not written")
    }
  }
  return url
}

struct FixtureError: Error, CustomStringConvertible {
  var description: String

  init(_ description: String) { self.description = description }
}

/// An image provider that has no images.
struct NoImages: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}

/// An RGBA bitmap whose user space has its origin at the top-left corner and y increasing downward,
/// as `Page.draw(rect:in:)` expects. Text is antialiased without font smoothing, as `TileRasterizer` draws it, so the
/// user's font-smoothing preference does not change the pixels.
func bitmap(width: Int, height: Int) -> CGContext {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setAllowsFontSmoothing(false)
  context.setShouldSmoothFonts(false)
  context.setAllowsAntialiasing(true)
  context.setShouldAntialias(true)
  context.translateBy(x: 0, y: CGFloat(height))
  context.scaleBy(x: 1, y: -1)
  return context
}

/// The colour of the pixel `x` from the left and `y` from the top of `ctx`, made by `bitmap(width:height:)`.
func pixel(_ ctx: CGContext, x: Int, y: Int) -> RGB {
  let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
  let offset = y * ctx.bytesPerRow + x * 4
  return RGB(r: bytes[offset], g: bytes[offset + 1], b: bytes[offset + 2])
}

/// The x of the rightmost pixel in `ctx`, made by `bitmap(width:height:)`, that is not the fallback dark
/// background, or -1 when every pixel is background.
func rightmostNonBackgroundX(_ ctx: CGContext) -> Int {
  let background = Theme.fallbackDark.background
  for x in stride(from: ctx.width - 1, through: 0, by: -1) {
    for y in 0..<ctx.height where pixel(ctx, x: x, y: y) != background { return x }
  }
  return -1
}

/// Whether any pixel of `ctx`, made by `bitmap(width:height:)`, is exactly `color`.
func containsColor(_ ctx: CGContext, _ color: RGB) -> Bool {
  rows(of: color, in: ctx) != nil
}

/// The first and last rows of `ctx`, made by `bitmap(width:height:)`, holding a pixel that is exactly
/// `color`, or `nil` when no pixel is.
func rows(of color: RGB, in ctx: CGContext) -> ClosedRange<Int>? {
  var first: Int?, last: Int?
  for y in 0..<ctx.height {
    for x in 0..<ctx.width where pixel(ctx, x: x, y: y) == color {
      if first == nil { first = y }
      last = y
      break
    }
  }
  guard let first, let last else { return nil }
  return first...last
}

/// The leftmost and rightmost columns of `ctx`, made by `bitmap(width:height:)`, holding a pixel that is exactly
/// `color` within `rows`, or `nil` when no pixel there is.
func columns(of color: RGB, in ctx: CGContext, rows: Range<Int>) -> ClosedRange<Int>? {
  var first: Int?, last: Int?
  for y in rows.clamped(to: 0..<ctx.height) {
    for x in 0..<ctx.width where pixel(ctx, x: x, y: y) == color {
      first = min(first ?? x, x)
      last = max(last ?? x, x)
    }
  }
  guard let first, let last else { return nil }
  return first...last
}

/// A raw page of `markdown` in the fallback dark theme at scale 2.
@MainActor func rawPage(_ markdown: String, widthPx: Int = 1200) -> Page {
  Page(
    raw: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
    metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1))
}

/// The page rows of source line `line`: from its top to the next line's top.
@MainActor func rows(ofLine line: Int, in page: Page) -> Range<Int> {
  Int(page.y(forSourceLine: line).rounded(.up))..<Int(page.y(forSourceLine: line + 1).rounded(.down))
}

/// `page` drawn whole into a bitmap made by `bitmap(width:height:)`.
@MainActor func drawWhole(_ page: Page, widthPx: Int = 1200) -> CGContext {
  page.ensureLayout(throughY: .infinity)
  let ctx = bitmap(width: widthPx, height: page.heightPx)
  page.draw(rect: CGRect(x: 0, y: 0, width: widthPx, height: page.heightPx), in: ctx)
  return ctx
}

/// Waits until every image `page` has started decoding is ready or has failed.
///
/// Waits on the decodes themselves, not on a clock. The tests share the main thread, and a decode's result reaches its
/// cell through the main queue, behind every main-actor test already queued; a deadline could pass while the result
/// waits its turn.
@MainActor func waitForImages(_ page: Page) async {
  await ImageAttachmentCell.waitForStartedDecodes()
  if page.isDecodingImages { Issue.record("an image was still decoding after every started decode finished") }
}

/// `page` drawn whole once, which starts decoding its images, then, once they are ready, drawn whole again.
@MainActor func drawWholeWithImages(_ page: Page, widthPx: Int = 1200) async -> CGContext {
  _ = drawWhole(page, widthPx: widthPx)
  await waitForImages(page)
  return drawWhole(page, widthPx: widthPx)
}

/// The preview text built for `markdown`, every block in one batch, in the fallback dark theme at scale 2.
@MainActor func builtText(_ markdown: String) -> NSAttributedString {
  var builder = AttributedBuilder(
    blocks: parseMarkdown(Data(markdown.utf8)).blocks, theme: .fallbackDark,
    typography: Typography(metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1)), images: NoImages(),
    highlights: HighlightStore())
  while builder.nextUnitFirstLine != nil { _ = builder.appendNextUnit() }
  return builder.finishBatch().text
}

/// A preview page of `markdown` in the fallback dark theme at scale 2.
@MainActor func page(_ markdown: String, widthPx: Int = 1200) -> Page {
  Page(
    preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
    metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
}
