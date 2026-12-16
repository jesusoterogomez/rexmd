import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing
import UniformTypeIdentifiers

@Suite struct AttachmentTests {
  // MARK: Image loading

  @Test func imageDeclaringTooManyPixelsIsNotLoaded() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // 144 megapixels, over the 100-megapixel limit.
    try blankPNG(width: 12_000, height: 12_000).write(to: directory.appendingPathComponent("huge.png"))
    #expect(FileImageProvider(baseDirectory: directory).image(source: "huge.png") == nil)
  }

  @Test func imageIsDecodedAtMostTenThousandPixelsLong() {
    let image = FileImageProvider(baseDirectory: fixturesDirectory).image(source: "tall.png")
    #expect(image?.height == 10_000)
    #expect((33...34).contains(image?.width ?? 0))
  }

  @Test func jpegOrientationIsApplied() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    writeImage(directory.appendingPathComponent("rotated.jpg"), width: 20, height: 10, type: .jpeg, orientation: 6)
    let image = FileImageProvider(baseDirectory: directory).image(source: "rotated.jpg")
    #expect(image?.width == 10)
    #expect(image?.height == 20)
  }

  @Test func loadsGifJpegAndSvg() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    writeImage(directory.appendingPathComponent("a.gif"), width: 30, height: 20, type: .gif)
    writeImage(directory.appendingPathComponent("a.jpg"), width: 30, height: 20, type: .jpeg)
    try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="30" height="20"><rect width="30" height="20" fill="red"/></svg>"#.utf8)
      .write(to: directory.appendingPathComponent("a.svg"))
    let images = FileImageProvider(baseDirectory: directory)
    for name in ["a.gif", "a.jpg", "a.svg"] {
      let image = images.image(source: name)
      #expect(image?.width == 30 && image?.height == 20, "\(name)")
    }
  }

  @Test func imageSourcesResolveLikeLinks() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for name in ["img.png", "a:b.png", "a%20b.png"] {
      writeImage(directory.appendingPathComponent(name), width: 200, height: 100, type: .png)
    }
    writeImage(directory.appendingPathComponent("a b.png"), width: 10, height: 10, type: .png)
    writeImage(directory.appendingPathComponent("c d.png"), width: 10, height: 10, type: .png)
    let images = FileImageProvider(baseDirectory: directory)
    #expect(images.image(source: "img.png?raw=true")?.width == 200)
    #expect(images.image(source: "img.png#section")?.width == 200)
    #expect(images.image(source: "file:img.png")?.width == 200)
    #expect(images.image(source: "a:b.png")?.width == 200)
    #expect(images.image(source: "a%20b.png")?.width == 200)  // the literal name before the decoded one
    #expect(images.image(source: "c%20d.png")?.width == 10)
    #expect(images.image(source: "data:image/png;base64,AAAA") == nil)
  }

  // MARK: Images in the page

  @MainActor @Test func imageCellDrawsFromOneBitmapAtItsDisplaySize() {
    let context = CGContext(
      data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let cell = ImageAttachmentCell(picture: context.makeImage()!, pixelsPerPoint: 2, maximumWidth: 500)
    #expect(cell.cellSize() == NSSize(width: 500, height: 500))
    #expect(cell.displayBitmap.width == 500 && cell.displayBitmap.height == 500)
  }

  @MainActor @Test func tallImageDoesNotSkewTheHeightEstimate() {
    let text = (1...3000).map { "Paragraph \($0) with a few words of text in it." }.joined(separator: "\n\n")
    let p = Page(
      preview: parseMarkdown(Data(("![t](tall.png)\n\n" + text).utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    #expect(!p.isLayoutComplete)
    let estimate = Double(p.heightPx)
    p.ensureLayout(throughY: .infinity)
    let exact = Double(p.heightPx)
    #expect(abs(estimate - exact) / exact < 0.1, "estimate \(estimate), exact \(exact)")
  }

  @MainActor @Test func linkedImagesShowPicturesAndRecordTheirLinks() {
    let markdown = "[![one](pixel.png)](https://a.example)\n[![two](pixel.png)](https://b.example)\n"
    let p = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    #expect(containsColor(drawWhole(p), RGB(r: 255, g: 0, b: 0)))
    #expect(p.links.map(\.destination) == ["https://a.example", "https://b.example"])
  }

  // MARK: Tables

  @MainActor @Test func fitKeepsNarrowColumnsAndShrinksTheRestInProportion() {
    #expect(TableAttachmentCell.fit([10, 600, 300], into: 310) == [10, 200, 100])
    #expect(TableAttachmentCell.fit([10, 20], into: 100) == [10, 20])
  }

  @MainActor @Test func manyColumnsStayInsideTheWidth() {
    let row = "|" + (0..<60).map { " c\($0) |" }.joined()
    let rule = "|" + String(repeating: "---|", count: 60)
    let ctx = drawWhole(page(row + "\n" + rule + "\n" + row + "\n"))
    #expect(rightmostNonBackgroundX(ctx) <= 1200 - 56)
  }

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

/// A new empty directory under the system's temporary directory.
private func temporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("rexmd-tests-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

/// Writes a solid red image file, with an EXIF orientation when one is given.
private func writeImage(_ url: URL, width: Int, height: Int, type: UTType, orientation: Int? = nil) {
  let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
  let properties = orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary }
  CGImageDestinationAddImage(destination, context.makeImage()!, properties)
  CGImageDestinationFinalize(destination)
}

/// A valid, all-black 1-bit greyscale PNG of `width` x `height` pixels. The file is small and quick to make, but
/// decoding it to an RGBA raster would need `width * height * 4` bytes.
private func blankPNG(width: Int, height: Int) throws -> Data {
  func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
    let typed = Array(type.utf8) + body
    return bigEndian(UInt32(body.count)) + typed + bigEndian(crc32(typed))
  }
  func bigEndian(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> (24 - 8 * $0) & 0xFF) } }
  func crc32(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
    }
    return ~crc
  }
  // Each row is a filter byte and `width` bits, all zero. A zlib stream is a 2-byte header, the raw deflate data and
  // the Adler-32 of the uncompressed bytes, which for n zero bytes is (n mod 65521) << 16 | 1.
  let rawCount = height * (1 + (width + 7) / 8)
  let deflated = try (Data(count: rawCount) as NSData).compressed(using: .zlib) as Data
  let adler = UInt32(rawCount % 65_521) << 16 | 1
  let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [1, 0, 0, 0, 0]
  let idat = [0x78, 0x01] + [UInt8](deflated) + bigEndian(adler)
  return Data([137, 80, 78, 71, 13, 10, 26, 10] + chunk("IHDR", header) + chunk("IDAT", idat) + chunk("IEND", []))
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
