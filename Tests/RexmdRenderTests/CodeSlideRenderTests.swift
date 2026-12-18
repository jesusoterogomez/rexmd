import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdRender
import Testing

private struct NoPictures: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}

/// A code line that never repeats itself, so a picture off by any number of columns differs from the tiles.
private func line(_ number: Int) -> String {
  "let value\(number) = " + (0..<40).map { "f(\($0 * 7 + number), \"s\($0)\")" }.joined(separator: " + ")
}

private let code = (1...4).map(line).joined(separator: "\n")
private let plain = "# Title\n\n```swift\n\(code)\n```\n\nAfter.\n"
private let alert = "# Title\n\n> [!NOTE]\n> A note.\n>\n> ```swift\n"
  + (1...4).map { "> " + line($0) }.joined(separator: "\n") + "\n> ```\n"
private let quote = "# Title\n\n> Quoted.\n>\n> ```\n" + (1...3).map { "> " + line($0) }.joined(separator: "\n")
  + "\n> ```\n"
/// Paragraphs before the block push it across the first tile's bottom edge.
private let crossing = "# Title\n\n" + (1...5).map { "Paragraph \($0) of some text.\n\n" }.joined()
  + "```swift\n\(code)\n```\n"
private let tall = "```swift\n" + (1...70).map(line).joined(separator: "\n") + "\n```\n"

/// A wide code block sliding sideways as a picture of its own: the picture shows, pixel for pixel, what the page's
/// tiles show across the block's column at any offset.
@MainActor @Suite(.timeLimit(.minutes(1))) struct CodeSlideRenderTests {

  /// A preview page of `markdown` at 1,200 px and scale 2 times `zoom`, laid out whole, with its code coloured.
  private func page(_ markdown: String, zoom: Double = 1) async -> Page {
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 1_200, scale: 2, zoom: zoom), images: NoPictures(), highlights: HighlightStore())
    let highlights = HighlightArrival()
    page.onHighlightsReady = { highlights.arrive() }
    page.ensureLayout(throughY: .infinity)
    if markdown.contains("```swift") {
      await highlights.wait()
      while !page.applyPendingHighlights().isEmpty {}
    }
    return page
  }

  private func firstCodeBlock(_ page: Page) throws -> Int {
    try #require((0..<8).first { page.codeBlockBox($0) != nil })
  }

  /// The picture of `columns` of block `block`'s strip, `rows` of the page.
  private func picture(_ page: Page, _ block: Int, columns: Range<Int>, rows: Range<Int>) -> Pixels {
    var bytes = [UInt8](repeating: 0, count: columns.count * rows.count * 4)
    bytes.withUnsafeMutableBytes {
      TileRasterizer.drawCodeSlide(page: page, block: block, columns: columns, rows: rows, into: $0.baseAddress!)
    }
    return Pixels(width: columns.count, height: rows.count, bytes: bytes)
  }

  /// Whether the tiles show, across `strip` and down `rows`, what `picture` (of `columns`) shows at the block's offset.
  private func tilesShow(
    _ picture: Pixels, columns: Range<Int>, rows: Range<Int>, strip: CGRect, of page: Page, block: Int
  ) -> Bool {
    let offset = Int(page.codeBlockOffsetPx(block))
    let sourceX = offset - columns.lowerBound, width = Int(strip.width)
    guard sourceX >= 0, sourceX + width <= picture.width else { return false }
    var tiles: [Int: Pixels] = [:]
    for y in rows {
      let index = y / TileRasterizer.tileHeightPx, row = y % TileRasterizer.tileHeightPx
      if tiles[index] == nil { tiles[index] = tile(page, index) }
      let start = (row * 1_200 + Int(strip.minX)) * 4
      let pictureStart = ((y - rows.lowerBound) * picture.width + sourceX) * 4
      guard tiles[index]!.bytes[start..<start + width * 4] == picture.bytes[pictureStart..<pictureStart + width * 4]
      else { return false }
    }
    return true
  }

  /// Scrolls `block` to each of `targets` in turn and checks the tiles against the picture there.
  private func expectMatches(
    _ page: Page, _ block: Int, columns: Range<Int>? = nil, rows: Range<Int>? = nil, targets: [Int],
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let strip = try #require(page.codeSlideStrip(block), sourceLocation: sourceLocation)
    let columns = columns ?? 0..<strip.totalWidthPx
    let rows = rows ?? Int(strip.rect.minY)..<Int(strip.rect.maxY)
    let pixels = picture(page, block, columns: columns, rows: rows)
    for target in targets {
      _ = page.scrollCodeBlock(block, byPx: Double(target) - page.codeBlockOffsetPx(block))
      #expect(
        tilesShow(pixels, columns: columns, rows: rows, strip: strip.rect, of: page, block: block),
        "offset \(page.codeBlockOffsetPx(block))", sourceLocation: sourceLocation)
    }
  }

  @Test(arguments: [plain, alert, quote, crossing])
  func aWideCodeBlocksPictureShowsWhatTheTilesShowAtAnyOffset(markdown: String) async throws {
    let page = await page(markdown)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    try expectMatches(page, block, targets: [0, 1, 517, 1_333, strip.rangePx])
  }

  /// A picture with room to stretch past both ends: columns before the code's first and after its last show the block's
  /// own background (its padding beside the strip, row by row), and the code between still matches the tiles at any
  /// offset, so the picture hands back to them at rest with no jump.
  @Test(arguments: [plain, alert, quote, crossing])
  func aPictureWithMarginsShowsTheBlocksBackgroundPastBothEnds(markdown: String) async throws {
    let page = await page(markdown)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    let margin = 121
    let columns = -margin..<(strip.totalWidthPx + margin), rows = Int(strip.rect.minY)..<Int(strip.rect.maxY)
    let pixels = picture(page, block, columns: columns, rows: rows)
    #expect(pixels.width == strip.totalWidthPx + 2 * margin)
    var tiles: [Int: Pixels] = [:]
    for y in rows {
      let index = y / TileRasterizer.tileHeightPx, row = y % TileRasterizer.tileHeightPx
      if tiles[index] == nil { tiles[index] = tile(page, index) }
      func tilePixel(_ x: Int) -> ArraySlice<UInt8> {
        let start = (row * 1_200 + x) * 4
        return tiles[index]!.bytes[start..<start + 4]
      }
      func picturePixel(_ x: Int) -> ArraySlice<UInt8> {
        let start = ((y - rows.lowerBound) * pixels.width + x) * 4
        return pixels.bytes[start..<start + 4]
      }
      let left = tilePixel(Int(strip.rect.minX) - 1), right = tilePixel(Int(strip.rect.maxX))
      #expect((0..<margin).allSatisfy { picturePixel($0) == left }, "row \(y), left")
      #expect(
        ((pixels.width - margin)..<pixels.width).allSatisfy { picturePixel($0) == right }, "row \(y), right")
    }
    try expectMatches(page, block, columns: columns, rows: rows, targets: [0, 1, 517, strip.rangePx])
  }

  @Test func aPictureOfSomeColumnsCanReachPastAnEnd() async throws {
    let page = await page(tall)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    let width = Int(strip.rect.width)
    let rows = (Int(strip.rect.minY) + 600)..<(Int(strip.rect.minY) + 900)
    try expectMatches(page, block, columns: -60..<(width + 400), rows: rows, targets: [0, 200, 400])
    let end = (strip.totalWidthPx - width - 300)..<(strip.totalWidthPx + 60)
    try expectMatches(page, block, columns: end, rows: rows, targets: [strip.rangePx - 300, strip.rangePx])
  }

  @Test func thePictureCrossesATileEdgeWhereTheBlockDoes() async throws {
    let page = await page(crossing)
    let strip = try #require(page.codeSlideStrip(try firstCodeBlock(page)))
    #expect(TileRasterizer.tileIndexes(intersecting: strip.rect).count == 2, "\(strip.rect)")
  }

  @Test func theSelectionAndFindMatchesSlideWithTheCode() async throws {
    let page = await page(plain)
    let block = try firstCodeBlock(page)
    let text = page.storage.mutableString
    let start = text.range(of: "value2").location, end = text.range(of: "f(126, ").location
    page.selection = NSRange(location: start, length: end - start)
    page.startFind(query: "\"s3\"", caseSensitive: false)
    _ = page.continueFind(budget: .seconds(5))
    _ = page.setCurrentFindMatch(1)
    try expectMatches(page, block, targets: [0, 300, 901, 2_000])
  }

  @Test func thePictureLeavesTheIndicatorOut() async throws {
    let page = await page(plain)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    let columns = 0..<strip.totalWidthPx, rows = Int(strip.rect.minY)..<Int(strip.rect.maxY)
    let without = picture(page, block, columns: columns, rows: rows)
    _ = page.showCodeIndicator(block, step: 3)
    #expect(picture(page, block, columns: columns, rows: rows) == without)
    // Drawing the picture leaves the page as it was: the indicator still shows, at the same offset.
    _ = page.scrollCodeBlock(block, byPx: 250)
    _ = picture(page, block, columns: columns, rows: rows)
    #expect(page.codeBlockOffsetPx(block) == 250)
    let thumb = try #require(page.codeIndicatorThumbRect(block))
    let shown = tile(page, Int(thumb.midY) / TileRasterizer.tileHeightPx)
    _ = page.showCodeIndicator(nil, step: 0)
    #expect(tile(page, Int(thumb.midY) / TileRasterizer.tileHeightPx) != shown)
  }

  @Test func aPictureOfSomeColumnsAndRowsShowsWhatTheTilesShowThere() async throws {
    let page = await page(tall)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    let width = Int(strip.rect.width)
    let columns = 700..<(700 + width + 900), rows = (Int(strip.rect.minY) + 600)..<(Int(strip.rect.minY) + 1_700)
    try expectMatches(page, block, columns: columns, rows: rows, targets: [700, 701, 1_000, 1_600])
  }

  @Test func atAFractionalZoomThePictureStillMatches() async throws {
    let page = await page(alert, zoom: 1.1)
    let block = try firstCodeBlock(page)
    let strip = try #require(page.codeSlideStrip(block))
    try expectMatches(page, block, targets: [0, 3, 777, strip.rangePx])
  }

  @Test func theStripIsTheColumnInsideTheBoxsPaddingInWholePixels() async throws {
    for zoom in [1.0, 1.1, 1.25] {
      let page = await page(quote, zoom: zoom)
      let block = try firstCodeBlock(page)
      let box = try #require(page.codeBlockBox(block))
      let strip = try #require(page.codeSlideStrip(block))
      #expect(strip.rect.minX > box.minX && strip.rect.maxX < box.maxX)
      #expect(strip.rect.minY == box.minY && strip.rect.maxY == box.maxY)
      #expect(strip.rect == strip.rect.integral)
      #expect(strip.rangePx > 0 && strip.totalWidthPx == Int(strip.rect.width) + strip.rangePx)
    }
  }

  @Test func onlyAWideCodeBlockHasAStrip() async throws {
    let page = await page("```\nfits\n```\n\n```\n\(line(1))\n```\n")
    #expect(page.codeSlideStrip(0) == nil)
    #expect(page.codeSlideStrip(1) != nil)
    #expect(page.codeSlideStrip(2) == nil)
  }
}
