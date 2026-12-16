import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdTerminal
import Testing

@Suite struct AttachmentTests {
  @MainActor @Test func tableFitsContentWidth() {
    let p = page("| a | b |\n|---|---|\n| " + String(repeating: "wide ", count: 80) + " | x |\n")
    p.ensureLayout(throughY: .infinity)
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    #expect(rightmostNonBackgroundX(ctx) <= 1200 - 56)  // inside the right margin (28 pt at 2x)
  }

  @MainActor @Test func narrowTableIsAGridAsWideAsItsContent() {
    let p = page("| a | b |\n|---|---|\n| 1 | 2 |\n")
    p.ensureLayout(throughY: .infinity)
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    #expect(rightmostNonBackgroundX(ctx) < 400)
    #expect(containsColor(ctx, Theme.fallbackDark.border))
    #expect(containsColor(ctx, Theme.fallbackDark.codeBackground))
  }

  @MainActor @Test func imageIsDrawnAndCapped() {
    let images = FileImageProvider(baseDirectory: fixturesDirectory)
    let p = Page(
      preview: parseMarkdown(Data("![r](pixel.png)\n\n![t](tall.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: images, highlights: HighlightStore())
    p.ensureLayout(throughY: .infinity)
    #expect(p.heightPx < 9000 + 400 + 600)
    let ctx = bitmap(width: 1200, height: 400)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 400), in: ctx)
    #expect(containsColor(ctx, RGB(r: 255, g: 0, b: 0)))
  }

  @MainActor @Test func imageIsDrawnUpright() {
    let p = Page(
      preview: parseMarkdown(Data("![two tone](any)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: TwoToneImage(), highlights: HighlightStore())
    p.ensureLayout(throughY: .infinity)
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    let red = rows(of: RGB(r: 255, g: 0, b: 0), in: ctx), blue = rows(of: RGB(r: 0, g: 0, b: 255), in: ctx)
    #expect(red != nil && blue != nil)
    if let red, let blue { #expect(red.upperBound < blue.lowerBound) }
  }

  @MainActor @Test func missingImageShowsAltText() {
    let p = Page(
      preview: parseMarkdown(Data("![alt](nope.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    p.ensureLayout(throughY: .infinity)
    let ctx = bitmap(width: 1200, height: p.heightPx)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: p.heightPx), in: ctx)
    #expect(containsColor(ctx, Theme.fallbackDark.muted))
  }

  @Test func missingAndRemoteImages() {
    let images = FileImageProvider(baseDirectory: fixturesDirectory)
    #expect(images.image(source: "nope.png") == nil)
    #expect(images.image(source: "https://example.com/a.png") == nil)
  }
}

/// A 100x100 image whose top half is red and bottom half blue, for any source.
private struct TwoToneImage: ImageProviding {
  func image(source: String) -> CGImage? {
    let context = CGContext(
      data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Core Graphics puts y = 0 at the bottom of a bitmap context, so the top half is y 50..<100.
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 50, width: 100, height: 50))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
    return context.makeImage()
  }
}
