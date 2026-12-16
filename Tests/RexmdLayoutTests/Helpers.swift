import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdTerminal

/// The URL of `Tests/Fixtures/<name>`, found from this file's location so every test target can use it.
func fixture(_ name: String) -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
    .appendingPathComponent(name)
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
/// as `Page.draw(rect:in:)` expects.
func bitmap(width: Int, height: Int) -> CGContext {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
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

/// A preview page of `markdown` in the fallback dark theme at scale 2.
@MainActor func page(_ markdown: String, widthPx: Int = 1200) -> Page {
  Page(
    preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
    metrics: LayoutMetrics(widthPx: widthPx, scale: 2, zoom: 1), images: NoImages(), highlights: HighlightStore())
}
