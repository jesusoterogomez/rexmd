import CoreGraphics
import Foundation
import RexmdDocument
@testable import RexmdLayout
import RexmdRender
import Testing

/// Draws every diagram as stripes on transparency, `size` points at the asked scale, so the page's background shows
/// between them.
@MainActor private final class StripedRenderer: DiagramRendering {
  var isUsable = true
  var size = CGSize(width: 1_000, height: 60)

  func render(
    source: String, colors: DiagramColors, scale: CGFloat, completion: @escaping @MainActor (DiagramResult) -> Void
  ) {
    let width = Int(size.width * scale), height = Int(size.height * scale)
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for stripe in 0..<(width / 30) {
      context.setFillColor(
        CGColor(srgbRed: CGFloat(stripe % 5) / 5, green: 0.6, blue: CGFloat(stripe % 3) / 3, alpha: stripe % 2 == 0 ? 1 : 0.5))
      context.fill(CGRect(x: stripe * 30, y: stripe % 7, width: 20, height: height - 14))
    }
    let image = context.makeImage()!, size = size
    DispatchQueue.main.async { MainActor.assumeIsolated { completion(.image(image, size: size)) } }
  }
}

private struct NoPictures: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiagramSlideRenderTests {
  /// A preview page of `markdown` at 1,200 px and scale 2, with its diagrams drawn and decoded.
  private func page(_ markdown: String, size: CGSize = CGSize(width: 1_000, height: 60)) async -> Page {
    let renderer = StripedRenderer()
    renderer.size = size
    let store = DiagramStore { renderer }
    func make() -> Page {
      Page(
        preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
        metrics: LayoutMetrics(widthPx: 1_200, scale: 2, zoom: 1), images: NoPictures(), highlights: HighlightStore(),
        diagrams: store)
    }
    let first = make()
    await OnceWaiter.wait { resume in first.onDiagramsReady = { resume() } }
    let page = make()
    page.ensureLayout(throughY: .infinity)
    for index in 0..<TileRasterizer.tileCount(pageHeightPx: page.heightPx) { _ = tile(page, index) }
    await ImageAttachmentCell.waitForStartedDecodes()
    return page
  }

  /// The slide's pixels, composed as the viewer composes them into shared memory.
  private func composed(_ slide: DiagramSlideSource) -> Pixels {
    var bytes = [UInt8](repeating: 0, count: slide.widthPx * slide.heightPx * 4)
    bytes.withUnsafeMutableBytes { ChromeRenderer.diagramSlide(slide, into: $0.baseAddress!) }
    return Pixels(width: slide.widthPx, height: slide.heightPx, bytes: bytes)
  }

  /// Whether the tiles show, across `box`, the slide's pixels from `sourceX` on.
  private func tilesShow(_ slide: Pixels, from sourceX: Int, in box: CGRect, of page: Page) -> Bool {
    var tiles: [Int: Pixels] = [:]
    for y in Int(box.minY)..<Int(box.maxY) {
      let index = y / TileRasterizer.tileHeightPx, row = y % TileRasterizer.tileHeightPx
      if tiles[index] == nil { tiles[index] = tile(page, index) }
      let tileBytes = tiles[index]!.bytes
      let start = (row * 1_200 + Int(box.minX)) * 4, length = Int(box.width) * 4
      let slideStart = ((y - Int(box.minY)) * slide.width + sourceX) * 4
      guard tileBytes[start..<start + length] == slide.bytes[slideStart..<slideStart + length] else { return false }
    }
    return true
  }

  @Test(arguments: [
    "# Title\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nAfter.\n",
    "# Title\n\n> [!NOTE]\n> ```mermaid\n> flowchart LR\n>   A --> B\n> ```\n",
  ])
  func aWideDiagramsSlideShowsWhatTheTilesShowAtAnyOffset(markdown: String) async throws {
    let page = await page(markdown)
    let block = try #require((0..<4).first { page.isDiagram($0) })
    let slide = try #require(page.diagramSlideSource(block))
    let box = try #require(page.codeBlockBox(block))
    #expect(slide.widthPx == 2_000 && slide.heightPx == 120)
    #expect(slide.frame.minX == box.minX && slide.frame.minY == box.minY && slide.frame.height == box.height)
    let pixels = composed(slide)
    var offset = 0
    for target in [0, 1, 517, 2_000] {
      _ = page.scrollCodeBlock(block, byPx: Double(target - offset))
      offset = Int(page.codeBlockOffsetPx(block))
      #expect(tilesShow(pixels, from: Int(box.minX - slide.frame.minX) + offset, in: box, of: page), "offset \(offset)")
    }
  }

  /// With room to stretch past both ends, the slide is wider by the margin on each side, which shows the page behind
  /// the diagram, and the diagram between still matches the tiles at any offset.
  @Test func aSlideWithMarginsShowsThePageBehindPastBothEnds() async throws {
    let page = await page("# Title\n\n> [!NOTE]\n> ```mermaid\n> flowchart LR\n>   A --> B\n> ```\n")
    let block = try #require((0..<4).first { page.isDiagram($0) })
    let slide = try #require(page.diagramSlideSource(block))
    let box = try #require(page.codeBlockBox(block))
    let margin = 121
    var bytes = [UInt8](repeating: 0, count: (slide.widthPx + 2 * margin) * slide.heightPx * 4)
    bytes.withUnsafeMutableBytes { ChromeRenderer.diagramSlide(slide, marginPx: margin, into: $0.baseAddress!) }
    let pixels = Pixels(width: slide.widthPx + 2 * margin, height: slide.heightPx, bytes: bytes)
    let background = RexmdRenderTests.pixels(of: slide.background)
    for y in 0..<slide.heightPx {
      let behind = background.bytes[y * 4..<y * 4 + 4]
      func at(_ x: Int) -> ArraySlice<UInt8> { pixels.bytes[(y * pixels.width + x) * 4..<(y * pixels.width + x) * 4 + 4] }
      #expect((0..<margin).allSatisfy { at($0) == behind }, "row \(y), left")
      #expect(((pixels.width - margin)..<pixels.width).allSatisfy { at($0) == behind }, "row \(y), right")
    }
    var offset = 0
    for target in [0, 517, 2_000] {
      _ = page.scrollCodeBlock(block, byPx: Double(target - offset))
      offset = Int(page.codeBlockOffsetPx(block))
      let sourceX = Int(box.minX - slide.frame.minX) + offset + margin
      #expect(tilesShow(pixels, from: sourceX, in: box, of: page), "offset \(offset)")
    }
  }

  @Test func theSlidesIndicatorIsWhereThePageDrawsItAndFollowsTheOffset() async throws {
    let page = await page("# Title\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nAfter.\n")
    let block = try #require((0..<4).first { page.isDiagram($0) })
    let box = try #require(page.codeBlockBox(block))
    let start = try #require(page.codeIndicatorThumbRect(block))
    #expect(start.minX == box.minX && start.maxY < box.maxY && start.minY > box.midY)
    _ = page.scrollCodeBlock(block, byPx: 10_000)
    let end = try #require(page.codeIndicatorThumbRect(block))
    #expect(end.maxX == box.maxX && end.width == start.width && end.minY == start.minY)
    // Drawn by the page, the thumb is where the rect says.
    _ = page.showCodeIndicator(block, step: 3)
    let row = tile(page, Int(end.midY) / TileRasterizer.tileHeightPx)
    _ = page.showCodeIndicator(nil, step: 0)
    let plain = tile(page, Int(end.midY) / TileRasterizer.tileHeightPx)
    let y = Int(end.midY) % TileRasterizer.tileHeightPx
    func at(_ pixels: Pixels, _ x: Int) -> ArraySlice<UInt8> { pixels.bytes[((y * 1_200) + x) * 4..<((y * 1_200) + x) * 4 + 4] }
    #expect(at(row, Int(end.midX)) != at(plain, Int(end.midX)))
    #expect(at(row, Int(end.minX) - 4) == at(plain, Int(end.minX) - 4))
  }

  @Test func onlyADiagramWiderThanTheColumnHasASlide() async throws {
    let markdown = "```mermaid\nflowchart LR\n  A --> B\n```\n\n```swift\nlet x = 1\n```\n"
    let fits = await page(markdown, size: CGSize(width: 200, height: 60))
    #expect(fits.isDiagram(0) && fits.diagramSlideSource(0) == nil && !fits.isWideDiagram(0))
    let wide = await page(markdown)
    #expect(wide.diagramSlideSource(0) != nil && wide.diagramSlideSource(1) == nil)
    #expect(wide.isWideDiagram(0) && !wide.isWideDiagram(1))
    // A diagram slides as its own picture, not as code.
    #expect(wide.codeSlideStrip(0) == nil)
  }
}
