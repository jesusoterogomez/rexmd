import CoreGraphics
import Foundation
import RexmdDocument
import RexmdLayout
import RexmdRender
import Testing
@testable import RexmdViewer

@MainActor @Suite struct TilePainterTests {
  /// A tile is kept as its own shared memory. Made again after a selection change, it is its kept pixels copied into
  /// its new memory with the changed rows redrawn there, which is the tile drawn whole.
  @Test func aTileMadeAgainFromItsKeptPixelsIsTheTileDrawnWhole() throws {
    let markdown = (1...12).map { "Paragraph \($0) has a few words on it." }.joined(separator: "\n\n")
    let page = Page(
      preview: parseMarkdown(Data(markdown.utf8)), theme: .fallbackDark,
      metrics: LayoutMetrics(widthPx: 400, scale: 2, zoom: 1), images: NoPainterImages(), highlights: HighlightStore())
    page.ensureLayout(throughY: .infinity)
    let bytes = 400 * TileRasterizer.tileHeightPx * 4
    let key = TileKey(page: 0, index: 0)
    let painter = TilePainter()
    var names: [String] = []
    defer {
      painter.removeAll()
      for name in names { unlinkSharedTile(name) }
    }

    let first = try #require(makeSharedObject(bytes: bytes))
    names.append(first.name)
    painter.paint(page: page, key: key, widthPx: 400, into: first, isBackgroundFilled: false)
    let unselected = drawn(page, bytes: bytes)

    let selection = NSRange(location: 3, length: 40)
    page.selection = selection
    painter.markChanged(page.selectionChangeRects(from: nil, to: selection), pageIndex: 0)
    let second = try #require(makeSharedObject(bytes: bytes))
    names.append(second.name)
    painter.paint(page: page, key: key, widthPx: 400, into: second, isBackgroundFilled: false)

    #expect(painter.partialCount == 1 && painter.wholeCount == 1)
    #expect(painter.keptBytes == bytes)
    let made = Array(UnsafeRawBufferPointer(start: second.memory, count: bytes))
    let whole = drawn(page, bytes: bytes)
    let matches = made == whole, selectionShows = whole != unselected
    #expect(matches)
    #expect(selectionShows)
  }

  /// Tile 0 of `page` at 400 px, drawn whole into memory of its own.
  private func drawn(_ page: Page, bytes: Int) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: bytes)
    pixels.withUnsafeMutableBytes { TileRasterizer.draw(page: page, index: 0, widthPx: 400, into: $0.baseAddress!) }
    return pixels
  }
}

private struct NoPainterImages: ImageProviding {
  func image(source: String) -> CGImage? { nil }
}
