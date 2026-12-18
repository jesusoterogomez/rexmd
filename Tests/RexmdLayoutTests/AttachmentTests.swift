import AppKit
import CoreGraphics
import Foundation
import ImageIO
import RexmdDocument
@testable import RexmdLayout
import RexmdTerminal
import Testing
import UniformTypeIdentifiers
import os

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

  @Test func animatedGifShowsItsFirstFrame() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Two frames: red, then blue.
    let url = directory.appendingPathComponent("two-frames.gif")
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
    for (r, b) in [(255, 0), (0, 255)] {
      let context = try #require(
        CGContext(
          data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(CGColor(srgbRed: CGFloat(r) / 255, green: 0, blue: CGFloat(b) / 255, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
      CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    }
    try #require(CGImageDestinationFinalize(destination))
    let image = try #require(FileImageProvider(baseDirectory: directory).image(source: "two-frames.gif"))
    var pixel = [UInt8](repeating: 0, count: 4)
    let reader = try #require(
      CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    reader.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    #expect(pixel[0] > 200 && pixel[2] < 50, "the first (red) frame, got \(pixel)")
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

  @Test func svgRasterIsAtMostSixteenMegapixels() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="10000" height="5000"><rect width="10000" height="5000" fill="red"/></svg>"#
    try Data(svg.utf8).write(to: directory.appendingPathComponent("big.svg"))
    let image = try #require(FileImageProvider(baseDirectory: directory).image(source: "big.svg"))
    #expect(image.width * image.height <= 16_000_000)
    #expect(image.width >= 5_600 && abs(image.width - 2 * image.height) <= 1, "\(image.width)x\(image.height)")
  }

  // MARK: Images in the page

  @MainActor @Test func twentyLargeImagesBuildWithoutDecoding() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    writeImage(directory.appendingPathComponent("photo.png"), width: 4000, height: 3000, type: .png)
    let images = CountingImages(directory: directory)
    let markdown = (1...20).map { "Photo \($0):\n\n![photo \($0)](photo.png)" }.joined(separator: "\n\n")
    let document = parseMarkdown(Data(markdown.utf8))
    var p: Page?
    let elapsed = ContinuousClock().measure {
      p = Page(
        preview: document, theme: .fallbackDark, metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
        images: images, highlights: HighlightStore())
    }
    #expect(elapsed < timingLimit(.milliseconds(100)))
    #expect(p?.images.count == 20)
    #expect(images.decodedSizes.isEmpty)
  }

  @MainActor @Test func imageShowsAPlaceholderUntilItsBitmapIsReady() async {
    let p = Page(
      preview: parseMarkdown(Data("![r](pixel.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    let ready = Count()
    p.onImagesReady = { ready.value += 1 }
    let red = RGB(r: 255, g: 0, b: 0)
    let first = drawWhole(p)
    let height = p.heightPx, laidOut = p.laidOutHeightPx
    #expect(!containsColor(first, red))
    #expect(containsColor(first, Theme.fallbackDark.codeBackground))
    await waitForImages(p)
    #expect(ready.value == 1)
    let rects = p.takeReadyImageRects()
    #expect(p.takeReadyImageRects().isEmpty)
    let second = drawWhole(p)
    #expect(p.heightPx == height && p.laidOutHeightPx == laidOut)
    let redRows = rows(of: red, in: second), redColumns = columns(of: red, in: second, rows: 0..<second.height)
    #expect(!containsColor(second, Theme.fallbackDark.codeBackground))
    if let redRows, let redColumns {
      let drawn = CGRect(x: redColumns.lowerBound, y: redRows.lowerBound, width: redColumns.count, height: redRows.count)
      #expect(rects == [drawn], "\(rects) \(drawn)")
      #expect(drawn.size == CGSize(width: 400, height: 200))
    } else {
      Issue.record("the image was not drawn once ready")
    }
  }

  @MainActor @Test func imageNeverDrawnIsNeverDecoded() async {
    let text = (1...200).map { "Paragraph \($0)." }.joined(separator: "\n\n")
    let images = CountingImages(directory: fixturesDirectory)
    let p = Page(
      preview: parseMarkdown(Data("![a](pixel.png)\n\n\(text)\n\n![b](pixel.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: images, highlights: HighlightStore())
    p.ensureLayout(throughY: .infinity)
    p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 512), in: bitmap(width: 1200, height: 512))
    await waitForImages(p)
    #expect(images.decodedSizes.count == 1)
    #expect(p.images.count == 2)
    #expect(p.images[0].readyBitmap != nil && p.images[1].readyBitmap == nil)
  }

  @MainActor @Test func pageDecodesImagesAtTheirDisplaySize() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    writeImage(directory.appendingPathComponent("photo.png"), width: 4000, height: 3000, type: .png)
    let images = CountingImages(directory: directory)
    let p = Page(
      preview: parseMarkdown(Data("![photo](photo.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: images, highlights: HighlightStore())
    _ = await drawWholeWithImages(p)
    let cell = try #require(p.images.first)
    // The content column is 1,088 px wide at this width and scale.
    #expect(cell.cellSize() == NSSize(width: 1088, height: 816))
    #expect(images.decodedSizes == [CGSize(width: 1088, height: 816)])
    #expect(cell.readyBitmap?.width == 1088 && cell.readyBitmap?.height == 816)
  }

  @MainActor @Test func pageFreedWhileAnImageDecodesIsReleased() async throws {
    weak var freedPage: Page?
    weak var freedCell: ImageAttachmentCell?
    autoreleasepool {
      let p = Page(
        preview: parseMarkdown(Data("![t](tall.png)\n".utf8)), theme: .fallbackDark,
        metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
        images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
      p.onImagesReady = { Issue.record("a freed page was told its images are ready") }
      p.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 512), in: bitmap(width: 1200, height: 512))
      #expect(p.isDecodingImages)
      freedPage = p
      freedCell = p.images.first
    }
    #expect(freedPage == nil)
    #expect(freedCell == nil)
    // The decode finishes and reports to a cell that no longer exists.
    try await Task.sleep(for: .milliseconds(300))
  }

  /// A page replaced before its queued decodes ran (every frame of a resize drag) costs no decoding.
  @MainActor @Test(.timeLimit(.minutes(1))) func queuedDecodeOfAFreedPageIsSkipped() async throws {
    let gate = DispatchSemaphore(value: 0)
    // Page A's decode holds the decode queue until the gate opens.
    let held = Page(
      preview: parseMarkdown(Data("![t](pixel.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: GatedImages(directory: fixturesDirectory, gate: gate),
      highlights: HighlightStore())
    held.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 512), in: bitmap(width: 1200, height: 512))
    let images = CountingImages(directory: fixturesDirectory)
    autoreleasepool {
      let freed = Page(
        preview: parseMarkdown(Data("![t](pixel.png)\n".utf8)), theme: .fallbackDark,
        metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: images, highlights: HighlightStore())
      freed.draw(rect: CGRect(x: 0, y: 0, width: 1200, height: 512), in: bitmap(width: 1200, height: 512))
      #expect(freed.isDecodingImages)
    }
    gate.signal()
    await ImageAttachmentCell.waitForStartedDecodes()
    #expect(images.decodedSizes.isEmpty)
    #expect(held.takeReadyImageRects().count == 1)
  }

  @MainActor @Test func imageThatFailsToDecodeShowsAltText() async {
    let p = Page(
      preview: parseMarkdown(Data("![alt text](pixel.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: CountingImages(directory: fixturesDirectory, failsDecoding: true), highlights: HighlightStore())
    let ctx = await drawWholeWithImages(p)
    #expect(containsColor(ctx, Theme.fallbackDark.muted))
    // The image's 400x200 frame starts at the top-left margin, (56, 56); its lower right holds no text, and shows
    // the background rather than the placeholder.
    #expect(pixel(ctx, x: 56 + 390, y: 56 + 190) == Theme.fallbackDark.background)
  }

  @MainActor @Test func hugeLineNumberOnAPageWithImagesDoesNotTrap() {
    let text = (1...3000).map { "Paragraph \($0)." }.joined(separator: "\n\n")
    let p = Page(
      preview: parseMarkdown(Data("![r](pixel.png)\n\n\(text)".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    #expect(!p.isLayoutComplete)
    let y = p.y(forSourceLine: .max)
    #expect(y.isFinite && y >= p.y(forSourceLine: 1))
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

  @MainActor @Test func linkedImagesShowPicturesAndRecordTheirLinks() async {
    let markdown = "[![one](pixel.png)](https://a.example)\n[![two](pixel.png)](https://b.example)\n"
    let p = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1),
      images: FileImageProvider(baseDirectory: fixturesDirectory), highlights: HighlightStore())
    #expect(containsColor(await drawWholeWithImages(p), RGB(r: 255, g: 0, b: 0)))
    #expect(p.links.map(\.destination) == ["https://a.example", "https://b.example"])
  }

  // MARK: Tables

  /// Line spacing in cells adds space between a wrapped cell's lines only: a table of one-line cells is as tall with it
  /// as without it, and each extra line of a wrapped cell adds it once.
  @MainActor @Test func cellLineSpacingLeavesOneLineRowsAlone() {
    func table(_ text: String, lineSpacing: CGFloat) -> CGSize {
      let font = NSFont.systemFont(ofSize: 30)
      let cell = NSAttributedString(string: text, attributes: [.font: font])
      let style = TableAttachmentCell.Style(
        paddingX: 16, paddingY: 10, line: 1, border: .black, headerFill: .black, cornerRadius: 12,
        minimumTextHeight: (font.ascender - font.descender + font.leading).rounded(.up), lineSpacing: lineSpacing)
      return TableAttachmentCell(
        header: [cell], rows: [[cell]], alignments: [.left], maximumWidth: 300, style: style
      ).cellSize()
    }
    #expect(table("one line", lineSpacing: 5) == table("one line", lineSpacing: 0))
    // Both rows wrap to the same number of lines, 35 px each at this size; each row has 2 × 10 px of padding, and the
    // table has three 1 px grid lines across.
    let words = "word word word word word word word word word word word word"
    let plain = table(words, lineSpacing: 0), spaced = table(words, lineSpacing: 5)
    let lines = Int(((plain.height - 3) / 2 - 20) / 35)
    #expect(lines >= 2)
    #expect(spaced.width == plain.width && spaced.height == plain.height + CGFloat(2 * (lines - 1) * 5), "\(spaced) \(plain)")
  }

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

  @MainActor @Test func imageIsDrawnAndCapped() async {
    let images = FileImageProvider(baseDirectory: fixturesDirectory)
    let p = Page(
      preview: parseMarkdown(Data("![r](pixel.png)\n\n![t](tall.png)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: images, highlights: HighlightStore())
    p.ensureLayout(throughY: .infinity)
    #expect(p.heightPx < 9000 + 400 + 600)
    let rect = CGRect(x: 0, y: 0, width: 1200, height: 400)
    p.draw(rect: rect, in: bitmap(width: 1200, height: 400))
    await waitForImages(p)
    let ctx = bitmap(width: 1200, height: 400)
    p.draw(rect: rect, in: ctx)
    #expect(containsColor(ctx, RGB(r: 255, g: 0, b: 0)))
  }

  @MainActor @Test func imageIsDrawnUpright() async {
    let p = Page(
      preview: parseMarkdown(Data("![two tone](any)\n".utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1200, scale: 2, zoom: 1), images: TwoToneImage(), highlights: HighlightStore())
    let ctx = await drawWholeWithImages(p)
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

/// Images from a folder through `FileImageProvider`, recording the pixel size of every image decoded, from any thread.
private final class CountingImages: SizingImageProviding {
  private let files: FileImageProvider
  /// When set, decoding at a pixel size yields no image although the header was read.
  private let failsDecoding: Bool
  private let decoded = OSAllocatedUnfairLock<[CGSize]>(initialState: [])

  init(directory: URL, failsDecoding: Bool = false) {
    files = FileImageProvider(baseDirectory: directory)
    self.failsDecoding = failsDecoding
  }

  /// The size of every image decoded so far, `.zero` for a decode that yielded none.
  var decodedSizes: [CGSize] { decoded.withLock { $0 } }

  func image(source: String) -> CGImage? { record(files.image(source: source)) }

  func naturalSize(source: String) -> CGSize? { files.naturalSize(source: source) }

  func image(source: String, pixelSize: CGSize) -> CGImage? {
    record(failsDecoding ? nil : files.image(source: source, pixelSize: pixelSize))
  }

  private func record(_ image: CGImage?) -> CGImage? {
    decoded.withLock { $0.append(image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero) }
    return image
  }
}

/// Images from a directory whose decodes wait for `gate` to open.
private final class GatedImages: SizingImageProviding {
  private let files: FileImageProvider
  private let gate: DispatchSemaphore

  init(directory: URL, gate: DispatchSemaphore) {
    files = FileImageProvider(baseDirectory: directory)
    self.gate = gate
  }

  func image(source: String) -> CGImage? { files.image(source: source) }

  func naturalSize(source: String) -> CGSize? { files.naturalSize(source: source) }

  func image(source: String, pixelSize: CGSize) -> CGImage? {
    gate.wait()
    gate.signal()
    return files.image(source: source, pixelSize: pixelSize)
  }
}

/// A counter changed from main-actor callbacks.
@MainActor private final class Count {
  var value = 0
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
